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
          let cycle = cycles[node] ?? fallbackCycle(for: node, in: scc)
          let diagnostic = HarnessCatalogDiagnostic.error(
            .roleCycle(cycle.names),
            "allowed-roles に循環参照があります（\(cycle.formatted)）。")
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
        let bfsTargets = targets.filter { node in
          guard let entry = repoRoles[node.name]?.evaluated else { return false }
          return entry.diagnostics.count < HarnessFileConfinement.Limits.maxEntryDiagnostics
        }
        let cycles = cyclesByNode(for: bfsTargets, in: scc, edges: edges)

        for node in targets {
          guard case .evaluated(var entry) = repoRoles[node.name],
            excludedUntrusted.insert(node.name).inserted
          else { continue }
          if entry.diagnostics.count < HarnessFileConfinement.Limits.maxEntryDiagnostics {
            let cycle = cycles[node] ?? fallbackCycle(for: node, in: scc)
            entry.diagnostics.append(
              .warning(
                .potentialRoleCycle(cycle.names),
                "信頼すると allowed-roles に循環参照が生じる可能性があります（\(cycle.formatted)）。"))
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

  private struct FormattedCycle {
    let names: [String]
    let formatted: String
  }

  private struct CycleSearchWorkspace {
    let scc: [RoleNode]
    let safeLabels: [String]
    let indexOf: [RoleNode: Int]
    let adj: [[Int]]
    var seenGen: [Int]
    var parent: [Int]
    var queue: [Int]
    var generation = 0
    var byCanonicalKey: [[Int]: FormattedCycle] = [:]

    init(scc: [RoleNode], edges: [RoleNode: [RoleNode]]) {
      self.scc = scc
      self.safeLabels = scc.map { HarnessCatalogDiagnostic.safeLabel($0.name) }
      let count = scc.count
      var indexOf: [RoleNode: Int] = [:]
      indexOf.reserveCapacity(count)
      for (idx, node) in scc.enumerated() {
        indexOf[node] = idx
      }
      var adj = [[Int]](repeating: [], count: count)
      for (idx, node) in scc.enumerated() {
        if let neighbors = edges[node] {
          adj[idx] = neighbors.compactMap { indexOf[$0] }
        }
      }
      self.indexOf = indexOf
      self.adj = adj
      self.seenGen = [Int](repeating: 0, count: count)
      self.parent = [Int](repeating: -1, count: count)
      self.queue = [Int](repeating: 0, count: count)
    }

    mutating func shortestCycleRing(startingAt start: Int) -> [Int] {
      generation += 1
      let gen = generation
      var head = 0
      var tail = 0
      for neighbor in adj[start] {
        if neighbor == start { return [start] }
        if seenGen[neighbor] != gen {
          seenGen[neighbor] = gen
          parent[neighbor] = start
          queue[tail] = neighbor
          tail += 1
        }
      }
      while head < tail {
        let current = queue[head]
        head += 1
        for neighbor in adj[current] {
          if neighbor == start {
            return reconstructRing(start: start, end: current)
          }
          if seenGen[neighbor] != gen {
            seenGen[neighbor] = gen
            parent[neighbor] = current
            queue[tail] = neighbor
            tail += 1
          }
        }
      }
      return [start]
    }

    mutating func formattedCycle(for ring: [Int]) -> FormattedCycle {
      let key = Self.canonicalRotation(ring)
      if let cached = byCanonicalKey[key] { return cached }
      var names: [String] = []
      var labels: [String] = []
      names.reserveCapacity(key.count + 1)
      labels.reserveCapacity(key.count + 1)
      for idx in key {
        names.append(scc[idx].name)
        labels.append(safeLabels[idx])
      }
      names.append(scc[key[0]].name)
      labels.append(safeLabels[key[0]])
      let entry = FormattedCycle(names: names, formatted: labels.joined(separator: " → "))
      byCanonicalKey[key] = entry
      return entry
    }

    private func reconstructRing(start: Int, end: Int) -> [Int] {
      var reversed: [Int] = [end]
      var cursor = end
      while cursor != start, parent[cursor] >= 0 {
        cursor = parent[cursor]
        reversed.append(cursor)
      }
      return reversed.reversed()
    }

    private static func canonicalRotation(_ ring: [Int]) -> [Int] {
      guard ring.count > 1 else { return ring }
      var minPos = 0
      for pos in 1..<ring.count where ring[pos] < ring[minPos] {
        minPos = pos
      }
      return minPos == 0 ? ring : Array(ring[minPos...]) + ring[..<minPos]
    }
  }

  /// 各対象ノードに対し、SCC 誘導部分グラフ上の BFS で自身を含む最短単純閉路を求める。
  /// 自己ループは事前除外済みのため長さ 2 閉路のみ対向ノードと共有し、同一閉路の表示文字列は最小回転キーで共有する。
  private static func cyclesByNode(
    for targets: [RoleNode], in scc: [RoleNode], edges: [RoleNode: [RoleNode]]
  ) -> [RoleNode: FormattedCycle] {
    guard !targets.isEmpty else { return [:] }
    var workspace = CycleSearchWorkspace(scc: scc, edges: edges)
    var result: [RoleNode: FormattedCycle] = [:]
    result.reserveCapacity(targets.count)
    for node in targets.sorted() where result[node] == nil {
      guard let start = workspace.indexOf[node] else { continue }
      let ring = workspace.shortestCycleRing(startingAt: start)
      let cycle = workspace.formattedCycle(for: ring)
      result[node] = cycle
      if ring.count == 2 {
        let partner = scc[ring[1]]
        if result[partner] == nil {
          result[partner] = cycle
        }
      }
    }
    return result
  }

  private static func fallbackCycle(for node: RoleNode, in scc: [RoleNode]) -> FormattedCycle {
    let names = scc.map(\.name) + [node.name]
    let formatted = names.map(HarnessCatalogDiagnostic.safeLabel).joined(separator: " → ")
    return FormattedCycle(names: names, formatted: formatted)
  }
}
