import Foundation

extension HarnessExtensionCatalogLoader {
  private typealias AgentReader = HarnessExtensionPackageReader

  private static let maxCollisionPaths = 8

  struct AgentsSection {
    let plugin: String?
    let rootPath: String
    var agents: [HarnessExtensionAgent] = []
    var incomplete = false
    private(set) var diagnostics: [HarnessExtensionLayerDiagnostic] = []

    init(plugin: String?, rootPath: String) {
      self.plugin = plugin
      self.rootPath = rootPath
    }

    mutating func report(
      _ diagnostic: HarnessExtensionDiagnostic, in reader: HarnessExtensionPackageReader,
      name: String? = nil
    ) {
      incomplete = true
      let limit = HarnessFileConfinement.Limits.maxEntryDiagnostics
      guard diagnostics.count < limit else {
        if diagnostics[limit - 1].diagnostic.code != .diagnosticLimitExceeded {
          diagnostics[limit - 1] = .init(
            source: reader.source, plugin: plugin, section: .agents, path: rootPath,
            diagnostic: .diagnosticLimitExceeded())
        }
        return
      }
      diagnostics.append(
        .init(
          source: reader.source, plugin: plugin, section: .agents,
          path: name.map(reader.childPath) ?? reader.rootPath, diagnostic: diagnostic))
    }
  }

  static func loadAgentsSection(
    _ reader: HarnessExtensionPackageReader, plugin: String?,
    budget: inout HarnessExtensionPackageReader.LayerBudget
  ) -> AgentsSection {
    let empty = AgentsSection(plugin: plugin, rootPath: reader.childPath("agents"))
    guard reader.hasOptionalChild("agents") else { return empty }
    var scan = AgentScan(section: empty)
    if budget.isExhausted {
      scan.section.report(.layerReadLimitExceeded(), in: reader, name: "agents")
      return scan.section
    }
    let result = reader.withSubdirectory("agents") { agents in
      scan.scan(agents, package: reader, budget: &budget)
      let files = loadAgentCandidates(
        scan.candidates, parent: agents, package: reader, budget: &budget)
      scan.section.agents = resolveAgentCollisions(files, source: reader.source, plugin: plugin)
      if budget.isExhausted {
        scan.section.report(.layerReadLimitExceeded(), in: agents)
      }
    }
    if case .failed(let failure) = result {
      scan.section.report(.fromConfinement(failure), in: reader, name: "agents")
    }
    return scan.section
  }

  private struct AgentFile {
    let filePath: String
    let relativePath: String
    let parsed: HarnessAgentDocumentParser.Outcome

    static func invalid(
      _ candidate: AgentFileCandidate, _ failure: HarnessFileConfinement.Failure
    ) -> Self {
      Self(
        filePath: AgentReader.joinedPath(candidate.parentResolvedPath, candidate.fileName),
        relativePath: candidate.relativePath,
        parsed: .init(
          localName: candidate.stem, collisionKey: nil,
          description: nil, instructions: nil, diagnostics: [.fromConfinement(failure)]))
    }
  }

  private static func loadAgentCandidates(
    _ candidates: [AgentFileCandidate], parent: AgentReader, package: AgentReader,
    budget: inout AgentReader.LayerBudget
  ) -> [AgentFile] {
    // パスの正規化で異なるディレクトリを同一視しない。
    let groups = Dictionary(grouping: candidates) {
      Array($0.parentSubdirs.joined(separator: "/").utf8)
    }
    var files: [AgentFile] = []
    for key in groups.keys.sorted(by: { $0.lexicographicallyPrecedes($1) }) {
      guard let group = groups[key], let first = group.first else { continue }
      do {
        try budget.consumeResolutionSteps(first.parentSubdirs.count)
      } catch { break }
      let failure = withAgentParent(parent, path: first.parentSubdirs[...]) { reader in
        loadAgentGroup(group, parent: reader, package: package, budget: &budget, files: &files)
      }
      if let failure { files += group.map { .invalid($0, $0.prefailure ?? failure) } }
      if budget.isExhausted { break }
    }
    return files
  }

  private static func loadAgentGroup(
    _ group: [AgentFileCandidate], parent: AgentReader, package: AgentReader,
    budget: inout AgentReader.LayerBudget, files: inout [AgentFile]
  ) {
    for candidate in group {
      guard !budget.isExhausted else { break }
      if let failure = candidate.prefailure {
        files.append(.invalid(candidate, failure))
        continue
      }
      do {
        guard
          let file = try readAgent(candidate, parent: parent, package: package, budget: &budget)
        else {
          files.append(.invalid(candidate, .notFound))
          continue
        }
        files.append(
          AgentFile(
            filePath: file.path, relativePath: candidate.relativePath,
            parsed: HarnessAgentDocumentParser.parse(
              data: file.data, fallbackLocalName: candidate.stem)))
      } catch is HarnessFileConfinement.LayerBudgetExceeded {
        break
      } catch {
        files.append(
          .invalid(candidate, (error as? HarnessFileConfinement.Failure) ?? .unreadable))
      }
    }
  }

  private static func withAgentParent(
    _ reader: AgentReader, path: ArraySlice<String>, _ body: (AgentReader) -> Void
  ) -> HarnessFileConfinement.Failure? {
    guard let name = path.first else {
      body(reader)
      return nil
    }
    switch reader.withSubdirectory(name, { withAgentParent($0, path: path.dropFirst(), body) }) {
    case .opened(let failure): return failure
    case .absent: return .notFound
    case .failed(let failure): return failure
    }
  }

  private static func readAgent(
    _ candidate: AgentFileCandidate, parent: AgentReader, package: AgentReader,
    budget: inout AgentReader.LayerBudget
  ) throws -> AgentReader.File? {
    if package.confinement == .strict, candidate.isSymlink {
      return try package.readOptionalFile(candidate.relativePath, budget: &budget)
    }
    do {
      return try parent.readOptionalDirectFile(candidate.fileName, budget: &budget)
    } catch HarnessFileConfinement.Failure.symlinkRejected where package.confinement == .strict {
      return try package.readOptionalFile(candidate.relativePath, budget: &budget)
    }
  }

  private static func resolveAgentCollisions(
    _ files: [AgentFile], source: HarnessExtensionSource, plugin: String?
  ) -> [HarnessExtensionAgent] {
    var paths: [String: [String]] = [:]
    for file in files {
      if let key = file.parsed.collisionKey { paths[key, default: []].append(file.relativePath) }
    }
    var collisions: [String: HarnessExtensionDiagnostic] = [:]
    for (key, group) in paths where group.count > 1 {
      let label = HarnessExtensionDiagnostic.safeLabel(key)
      var locations = group.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        .prefix(maxCollisionPaths).map(HarnessExtensionDiagnostic.safeLabel)
      let rest = group.count - locations.count
      if rest > 0 { locations.append("ほか \(rest) 件") }
      collisions[key] = .error(
        .agentNameCollision(key),
        "エージェント名「\(label)」が同一コンテナ内で衝突しています（\(locations.joined(separator: "、"))）。")
    }
    return files.map { file in
      let parsed = file.parsed
      var diagnostics = parsed.diagnostics
      if let collision = parsed.collisionKey.flatMap({ collisions[$0] }) {
        HarnessExtensionDiagnostic.appendBounded(collision, into: &diagnostics)
      }
      let valid = parsed.description != nil && !diagnostics.contains { $0.severity == .error }
      return HarnessExtensionAgent(
        name: .init(plugin: plugin, localName: parsed.localName), source: source,
        filePath: file.filePath, relativePath: file.relativePath,
        description: valid ? parsed.description : nil,
        instructions: valid ? parsed.instructions : nil,
        validity: valid ? .valid : .invalid, diagnostics: diagnostics)
    }.sorted {
      if !$0.name.rawValue.utf8.elementsEqual($1.name.rawValue.utf8) { return $0.name < $1.name }
      return $0.relativePath.utf8.lexicographicallyPrecedes($1.relativePath.utf8)
    }
  }
}
