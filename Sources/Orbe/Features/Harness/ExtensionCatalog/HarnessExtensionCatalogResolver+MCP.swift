import Foundation

extension HarnessExtensionCatalogResolver {
  struct MCPResolution: Equatable, Sendable {
    let servers: [HarnessExtensionRuntimeMCPServer]
    let collisions: [HarnessExtensionMCPCollision]

    var collidedNames: Set<String> { Set(collisions.map(\.serverName)) }
  }

  static func resolveMCP(_ layers: LoadedLayers) -> MCPResolution {
    var candidates = standaloneMCPServers(
      user: layers.user.standalone, repository: layers.repository?.standalone)
    for (package, _) in activePluginPackages(layers) {
      candidates += package.mcpServers.compactMap(runtimeMCPServer)
    }
    let grouped = Dictionary(grouping: candidates, by: \.name)
    var servers: [HarnessExtensionRuntimeMCPServer] = []
    var collisions: [HarnessExtensionMCPCollision] = []
    for name in grouped.keys.sorted(by: { $0.utf8.lexicographicallyPrecedes($1.utf8) }) {
      guard let group = grouped[name] else { continue }
      guard group.count > 1 else {
        servers += group
        continue
      }
      collisions.append(collision(name, sources: group.map(\.origin)))
    }
    return MCPResolution(servers: servers, collisions: collisions)
  }

  static func standaloneMCPEntries(
    _ package: HarnessExtensionPackage, counterpart: HarnessExtensionPackage?, isTrusted: Bool,
    collided: Set<String>
  ) -> [HarnessExtensionMCPServerEntry] {
    package.mcpServers.map { server in
      let other = counterpart?.mcpServers.first { $0.name == server.name }
      let (status, isActive) = standaloneRelation(
        validity: server.validity, otherValidity: other?.validity,
        isRepository: package.source == .repository, isTrusted: isTrusted)
      let isConflicted = isActive && collided.contains(server.name)
      return HarnessExtensionMCPServerEntry(
        server: server, isActive: isActive && !isConflicted, overrideStatus: status,
        isConflicted: isConflicted)
    }
  }

  static func pluginMCPEntries(
    _ plugin: HarnessExtensionPlugin, isActive: Bool,
    overrideStatus: HarnessExtensionOverrideStatus, collided: Set<String>
  ) -> [HarnessExtensionMCPServerEntry] {
    (plugin.package?.mcpServers ?? []).map { server in
      let isCandidate = isActive && server.validity == .valid
      let isConflicted = isCandidate && collided.contains(server.name)
      return HarnessExtensionMCPServerEntry(
        server: server, isActive: isCandidate && !isConflicted, overrideStatus: overrideStatus,
        isConflicted: isConflicted)
    }
  }

  private static func standaloneMCPServers(
    user: HarnessExtensionPackage, repository: HarnessExtensionPackage?
  ) -> [HarnessExtensionRuntimeMCPServer] {
    let fromRepository = (repository?.mcpServers ?? []).compactMap(runtimeMCPServer)
    let overridden = Set(fromRepository.map(\.name))
    return fromRepository
      + user.mcpServers.filter { !overridden.contains($0.name) }.compactMap(runtimeMCPServer)
  }

  private static func runtimeMCPServer(
    _ server: HarnessExtensionMCPServer
  ) -> HarnessExtensionRuntimeMCPServer? {
    guard server.validity == .valid, let transport = server.transport else { return nil }
    return HarnessExtensionRuntimeMCPServer(
      name: server.name,
      origin: HarnessExtensionMCPSource(source: server.source, plugin: server.plugin),
      pluginRootPath: server.pluginRootPath, transport: transport)
  }

  private static func collision(
    _ name: String, sources: [HarnessExtensionMCPSource]
  ) -> HarnessExtensionMCPCollision {
    let ordered = sources.sorted { lhs, rhs in
      switch (lhs.plugin, rhs.plugin) {
      case (nil, _): return rhs.plugin != nil
      case (_, nil): return false
      case (let left?, let right?): return left.utf8.lexicographicallyPrecedes(right.utf8)
      }
    }
    let labels = ordered.map { origin in
      let layer = HarnessExtensionRuntimeView.layerName(origin.source)
      guard let plugin = origin.plugin else { return "\(layer)の単発" }
      return "\(layer)のプラグイン「\(HarnessExtensionDiagnostic.safeLabel(plugin))」"
    }
    let label = HarnessExtensionDiagnostic.safeLabel(name)
    return HarnessExtensionMCPCollision(
      serverName: name, sources: ordered,
      diagnostic: .error(
        .mcpServerNameCollision(name),
        "MCP サーバー名「\(label)」が複数の供給源（\(labels.joined(separator: "、"))）で定義されているため、いずれも接続しません。"
      ))
  }
}

extension HarnessExtensionRuntimeView {
  func resolveMCPServers(searchPATH: String?) -> HarnessResolvedMCPServers {
    var servers: [HarnessACPMCPServer] = []
    var excluded: [HarnessExcludedMCPServer] = []
    for server in mcpServers {
      switch server.transport {
      case .stdio(let command, let args, let env):
        let executable: String?
        switch command {
        case .packageRelative(let resolvedPath, _): executable = resolvedPath
        case .absolutePath(let path): executable = path
        case .bareCommand(let name):
          executable = HarnessProcess.resolveExecutable(name, path: searchPATH)
        }
        guard let executable else {
          excluded.append(HarnessExcludedMCPServer(name: server.name, reason: .commandNotFound))
          continue
        }
        let rootVariables = HarnessPluginRootVariable.allCases.map {
          HarnessACPMCPServer.EnvEntry(name: $0.rawValue, value: server.pluginRootPath)
        }
        let ownNames = Set(rootVariables.map(\.name))
        servers.append(
          HarnessACPMCPServer(
            name: server.name, command: executable, args: args,
            env: env.filter { !ownNames.contains($0.name) } + rootVariables))
      case .http(let url, let headers):
        servers.append(.http(name: server.name, url: url, headers: headers))
      }
    }
    return HarnessResolvedMCPServers(servers: servers, excluded: excluded)
  }
}
