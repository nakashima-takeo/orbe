import Foundation

extension HarnessCatalogResolver {
  /// Step 3a: 有効候補グラフの反復 Tarjan SCC。混合 SCC はリポジトリ層側のみを不正化してユーザー層を保護する。
  static func resolveActiveCycles(
    userRoles: inout [String: EvaluatedRole],
    repoRoles: inout [String: RepoEntry<EvaluatedRole>],
    repoRolesIncomplete: Bool
  ) {
    while true {
      let (vertices, edges) = buildGraph(
        userRoles: userRoles,
        repoRoles: repoRoles,
        includeUntrustedRepo: false,
        excludedUntrustedRepo: [],
        repoRolesIncomplete: repoRolesIncomplete
      )
      let cyclicSCCs = tarjanSCC(vertices: vertices, edges: edges).filter { $0.count > 1 }
      guard !cyclicSCCs.isEmpty else { return }

      var removedAny = false
      for scc in cyclicSCCs {
        let hasRepo = scc.contains { $0.source == .repository }
        let hasUser = scc.contains { $0.source == .user }
        let targets = (hasRepo && hasUser) ? scc.filter { $0.source == .repository } : scc
        let cycles = cyclesByNode(for: targets, in: scc, edges: edges)

        for node in targets {
          let cyclePath = cycles[node] ?? (scc.map(\.name) + [node.name])
          let formatted = cyclePath.map(HarnessCatalogDiagnostic.safeLabel).joined(separator: " → ")
          let diagnostic = HarnessCatalogDiagnostic.error(
            .roleCycle(cyclePath),
            "allowed-roles に循環参照があります（\(formatted)）。")
          switch node.source {
          case .repository:
            if case .evaluated(var entry) = repoRoles[node.name], entry.validity == .valid {
              entry.appendValidationDiagnostic(diagnostic)
              repoRoles[node.name] = .evaluated(entry)
              removedAny = true
            }
          case .user:
            if var entry = userRoles[node.name], entry.validity == .valid {
              entry.appendValidationDiagnostic(diagnostic)
              userRoles[node.name] = entry
              removedAny = true
            }
          }
        }
      }
      if !removedAny { return }
    }
  }

  /// Step 3b: 未信頼リポジトリ役割を仮に信頼済みとした予測循環検出。`.warning` のみを付与し有効性は変えない。
  static func annotatePotentialCycles(
    userRoles: [String: EvaluatedRole],
    repoRoles: inout [String: RepoEntry<EvaluatedRole>],
    repoRolesIncomplete: Bool
  ) {
    var excludedUntrusted: Set<String> = []
    while true {
      let (vertices, edges) = buildGraph(
        userRoles: userRoles,
        repoRoles: repoRoles,
        includeUntrustedRepo: true,
        excludedUntrustedRepo: excludedUntrusted,
        repoRolesIncomplete: repoRolesIncomplete
      )
      let cyclicSCCs = tarjanSCC(vertices: vertices, edges: edges).filter { $0.count > 1 }
      guard !cyclicSCCs.isEmpty else { return }

      var flaggedAny = false
      for scc in cyclicSCCs {
        let targets = scc.filter { node in
          guard node.source == .repository, let entry = repoRoles[node.name]?.evaluated else {
            return false
          }
          return entry.trustState == .untrusted && entry.validity == .valid
            && !excludedUntrusted.contains(node.name)
        }
        let cycles = cyclesByNode(for: targets, in: scc, edges: edges)

        for node in targets {
          guard case .evaluated(var entry) = repoRoles[node.name],
            excludedUntrusted.insert(node.name).inserted
          else { continue }
          if entry.diagnostics.count < HarnessFileConfinement.Limits.maxEntryDiagnostics {
            let cyclePath = cycles[node] ?? (scc.map(\.name) + [node.name])
            let formatted = cyclePath.map(HarnessCatalogDiagnostic.safeLabel).joined(
              separator: " → ")
            entry.diagnostics.append(
              .warning(
                .potentialRoleCycle(cyclePath),
                "信頼すると allowed-roles に循環参照が生じる可能性があります（\(formatted)）。"))
          }
          repoRoles[node.name] = .evaluated(entry)
          flaggedAny = true
        }
      }
      if !flaggedAny { return }
    }
  }

  private static func buildGraph(
    userRoles: [String: EvaluatedRole],
    repoRoles: [String: RepoEntry<EvaluatedRole>],
    includeUntrustedRepo: Bool,
    excludedUntrustedRepo: Set<String>,
    repoRolesIncomplete: Bool
  ) -> (vertices: [RoleNode], edges: [RoleNode: [RoleNode]]) {
    var activeUser: Set<String> = []
    var activeRepo: Set<String> = []
    var vertices: [RoleNode] = []

    for (name, role) in userRoles where role.validity == .valid {
      activeUser.insert(name)
      vertices.append(RoleNode(name: name, source: .user))
    }
    for (name, item) in repoRoles {
      guard case .evaluated(let role) = item, role.validity == .valid else { continue }
      if role.trustState == .trusted
        || (includeUntrustedRepo && !excludedUntrustedRepo.contains(name))
      {
        activeRepo.insert(name)
        vertices.append(RoleNode(name: name, source: .repository))
      }
    }
    vertices.sort()

    let repoNames = Set(repoRoles.keys)
    var edges: [RoleNode: [RoleNode]] = [:]
    for node in vertices {
      let allowed =
        node.source == .repository
        ? (repoRoles[node.name]?.evaluated?.raw.allowedRoles ?? [])
        : (userRoles[node.name]?.raw.allowedRoles ?? [])
      let targets = resolveOutgoingEdges(
        source: node.source, allowed: allowed,
        repoNames: repoNames,
        active: (user: activeUser, repo: activeRepo),
        repoRolesIncomplete: repoRolesIncomplete)
      if !targets.isEmpty {
        edges[node] = targets
      }
    }
    return (vertices, edges)
  }

  private static func resolveOutgoingEdges(
    source: HarnessRoleSource,
    allowed: [String],
    repoNames: Set<String>,
    active: (user: Set<String>, repo: Set<String>),
    repoRolesIncomplete: Bool
  ) -> [RoleNode] {
    var targets: Set<RoleNode> = []
    for name in allowed {
      switch source {
      case .repository:
        if repoNames.contains(name) {
          if active.repo.contains(name) {
            targets.insert(RoleNode(name: name, source: .repository))
          }
        } else if !repoRolesIncomplete, active.user.contains(name) {
          targets.insert(RoleNode(name: name, source: .user))
        }
      case .user:
        if active.repo.contains(name) {
          targets.insert(RoleNode(name: name, source: .repository))
        } else if active.user.contains(name) {
          targets.insert(RoleNode(name: name, source: .user))
        }
      }
    }
    return targets.sorted()
  }

  /// 反復 Tarjan SCC。頂点・辺とも `RoleNode` 昇順で決定的な強連結成分一覧を返す。
  static func tarjanSCC(
    vertices: [RoleNode], edges: [RoleNode: [RoleNode]]
  ) -> [[RoleNode]] {
    var nextIndex = 0
    var indexOf: [RoleNode: Int] = [:]
    var lowlink: [RoleNode: Int] = [:]
    var onStack: Set<RoleNode> = []
    var tarjanStack: [RoleNode] = []
    var callStack: [(node: RoleNode, neighborPos: Int)] = []
    var components: [[RoleNode]] = []

    for root in vertices where indexOf[root] == nil {
      indexOf[root] = nextIndex
      lowlink[root] = nextIndex
      nextIndex += 1
      tarjanStack.append(root)
      onStack.insert(root)
      callStack.append((root, 0))

      while let frame = callStack.last {
        let v = frame.node
        let neighbors = edges[v] ?? []
        if frame.neighborPos < neighbors.count {
          let w = neighbors[frame.neighborPos]
          callStack[callStack.count - 1].neighborPos = frame.neighborPos + 1
          if indexOf[w] == nil {
            indexOf[w] = nextIndex
            lowlink[w] = nextIndex
            nextIndex += 1
            tarjanStack.append(w)
            onStack.insert(w)
            callStack.append((w, 0))
          } else if onStack.contains(w), let wIdx = indexOf[w], let vLow = lowlink[v] {
            lowlink[v] = min(vLow, wIdx)
          }
        } else {
          callStack.removeLast()
          if let parent = callStack.last?.node, let pLow = lowlink[parent], let vLow = lowlink[v] {
            lowlink[parent] = min(pLow, vLow)
          }
          if lowlink[v] == indexOf[v] {
            var component: [RoleNode] = []
            while let popped = tarjanStack.popLast() {
              onStack.remove(popped)
              component.append(popped)
              if popped == v { break }
            }
            component.sort()
            components.append(component)
          }
        }
      }
    }
    return components.sorted { lhs, rhs in
      guard let lFirst = lhs.first, let rFirst = rhs.first else { return lhs.count < rhs.count }
      return lFirst < rFirst
    }
  }

  /// 合体 SCC の各対象ノードに対し、自身を含む最短単純閉路を `RoleNode` 単位で共有キャッシュして求める。
  private static func cyclesByNode(
    for targets: [RoleNode], in scc: [RoleNode], edges: [RoleNode: [RoleNode]]
  ) -> [RoleNode: [String]] {
    let members = Set(scc)
    var cache: [RoleNode: [String]] = [:]
    for node in targets.sorted() where cache[node] == nil {
      let cycleNodes = shortestCycle(startingAt: node, members: members, edges: edges)
      let names = cycleNodes.map(\.name)
      for covered in cycleNodes where cache[covered] == nil {
        cache[covered] = names
      }
    }
    return cache
  }

  /// 指定ノードを起点に BFS で自身へ戻る最短の単純閉路を決定的に抽出する。
  private static func shortestCycle(
    startingAt start: RoleNode, members: Set<RoleNode>, edges: [RoleNode: [RoleNode]]
  ) -> [RoleNode] {
    var parent: [RoleNode: RoleNode] = [:]
    var queue: [RoleNode] = []
    var head = 0

    for neighbor in edges[start] ?? [] where members.contains(neighbor) {
      if neighbor == start { return [start, start] }
      if parent[neighbor] == nil {
        parent[neighbor] = start
        queue.append(neighbor)
      }
    }

    while head < queue.count {
      let current = queue[head]
      head += 1
      for neighbor in edges[current] ?? [] where members.contains(neighbor) {
        if neighbor == start {
          return reconstructCycle(start: start, end: current, parent: parent)
        }
        if parent[neighbor] == nil {
          parent[neighbor] = current
          queue.append(neighbor)
        }
      }
    }
    return [start, start]
  }

  private static func reconstructCycle(
    start: RoleNode, end: RoleNode, parent: [RoleNode: RoleNode]
  ) -> [RoleNode] {
    var reversed: [RoleNode] = [end]
    var cursor = end
    while cursor != start, let prev = parent[cursor] {
      reversed.append(prev)
      cursor = prev
    }
    return Array(reversed.reversed()) + [start]
  }
}
