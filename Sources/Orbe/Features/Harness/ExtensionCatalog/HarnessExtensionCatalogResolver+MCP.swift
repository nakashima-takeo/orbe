import Foundation

private struct MCPDefinition: Hashable {
  let source: HarnessExtensionSource
  let plugin: String?
  let name: String

  init(_ server: HarnessExtensionMCPServer) {
    source = server.source
    plugin = server.plugin
    name = server.name
  }
}

extension HarnessExtensionCatalogResolver {
  struct MCPResolution: Equatable, Sendable {
    private(set) var servers: [HarnessExtensionRuntimeMCPServer] = []
    private var connectedNames: [MCPDefinition: String] = [:]
    private var usedNames: Set<String> = []

    mutating func connect(_ server: HarnessExtensionMCPServer) {
      guard server.validity == .valid, let transport = server.transport else { return }
      if let shared = servers.first(where: {
        $0.definedName == server.name && $0.transport == transport
      }) {
        connectedNames[MCPDefinition(server)] = shared.name
        return
      }
      let name = connectionName(for: server)
      usedNames.insert(name)
      connectedNames[MCPDefinition(server)] = name
      servers.append(
        HarnessExtensionRuntimeMCPServer(
          name: name, definedName: server.name, pluginRootPath: server.pluginRootPath,
          transport: transport))
    }

    func connectedName(of server: HarnessExtensionMCPServer) -> String? {
      connectedNames[MCPDefinition(server)]
    }

    private func connectionName(for server: HarnessExtensionMCPServer) -> String {
      guard usedNames.contains(server.name) else { return server.name }
      let base = [server.plugin, server.name].compactMap { $0 }.joined(separator: "_")
      return HarnessPluginNaming.available(
        base, maxLength: HarnessIdentifier.maxMCPServerNameBytes, isTaken: usedNames.contains)
    }
  }

  static func resolveMCP(_ layers: LoadedLayers) -> MCPResolution {
    let repository = layers.repository?.standalone.mcpServers ?? []
    let overridden = Set(repository.filter { $0.validity == .valid }.map(\.name))
    let user = layers.user.standalone.mcpServers.filter { !overridden.contains($0.name) }
    let plugins = activePluginPackages(layers).flatMap(\.package.mcpServers)
    var resolution = MCPResolution()
    for server in repository + user + plugins { resolution.connect(server) }
    return resolution
  }

  static func standaloneMCPEntries(
    _ package: HarnessExtensionPackage, counterpart: HarnessExtensionPackage?, isTrusted: Bool,
    mcp: MCPResolution
  ) -> [HarnessExtensionMCPServerEntry] {
    package.mcpServers.map { server in
      let other = counterpart?.mcpServers.first { $0.name == server.name }
      let (status, isActive) = standaloneRelation(
        validity: server.validity, otherValidity: other?.validity,
        isRepository: package.source == .repository, isTrusted: isTrusted)
      return HarnessExtensionMCPServerEntry(
        server: server, isActive: isActive, overrideStatus: status,
        connectedName: isActive ? mcp.connectedName(of: server) : nil)
    }
  }

  static func pluginMCPEntries(
    _ plugin: HarnessExtensionPlugin, isActive: Bool,
    overrideStatus: HarnessExtensionOverrideStatus, mcp: MCPResolution
  ) -> [HarnessExtensionMCPServerEntry] {
    (plugin.package?.mcpServers ?? []).map { server in
      let isServerActive = isActive && server.validity == .valid
      return HarnessExtensionMCPServerEntry(
        server: server, isActive: isServerActive, overrideStatus: overrideStatus,
        connectedName: isServerActive ? mcp.connectedName(of: server) : nil)
    }
  }

  static func pluginContext(
    _ package: HarnessExtensionPackage, mcp: MCPResolution
  ) -> HarnessPluginContext {
    HarnessPluginContext(
      rootPath: package.resolvedRootPath,
      renamedMCPServers: package.mcpServers.compactMap { server in
        guard let connected = mcp.connectedName(of: server), connected != server.name else {
          return nil
        }
        return .init(name: server.name, connectedName: connected)
      })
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
