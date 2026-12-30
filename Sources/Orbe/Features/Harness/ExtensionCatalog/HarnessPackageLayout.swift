enum HarnessPluginFormat: CaseIterable, Equatable, Sendable {
  case claude
  case cursor
  case agentPlugins

  var manifestPath: String {
    switch self {
    case .claude: ".claude-plugin/plugin.json"
    case .cursor: ".cursor-plugin/plugin.json"
    case .agentPlugins: "plugin.json"
    }
  }
}

struct HarnessPluginDeclarations: Equatable, Sendable {
  enum MCPServers: Equatable, Sendable {
    case path(String)
    case inline([String: HarnessJSONValue], definedIn: String)
  }

  var skills: [String]?
  var agents: [String]?
  var mcpServers: [MCPServers]?
}

struct HarnessPackageLayout: Equatable, Sendable {
  enum DocumentPlace: Equatable, Sendable {
    case tree(String, isDeclared: Bool)
    case declared(String)
    case rootSkill(unlessExists: String)
  }

  enum MCPPlace: Equatable, Sendable {
    case firstExisting([String])
    case declared(String)
    case inline([String: HarnessJSONValue], definedIn: String)
  }

  static let skillsFolder = "skills"
  static let agentsFolder = "agents"
  static let mcpFile = "mcp.json"
  static let claudeMCPFile = ".mcp.json"

  static let standalone = HarnessPackageLayout(
    skills: [.tree(skillsFolder, isDeclared: false)],
    agents: [.tree(agentsFolder, isDeclared: false)],
    mcpServers: [.firstExisting([mcpFile])])

  let skills: [DocumentPlace]
  let agents: [DocumentPlace]
  let mcpServers: [MCPPlace]

  static func plugin(
    format: HarnessPluginFormat, declarations: HarnessPluginDeclarations
  ) -> HarnessPackageLayout {
    HarnessPackageLayout(
      skills: skills(format: format, declared: declarations.skills),
      agents: declarations.agents.map { documentPlaces($0, folder: agentsFolder) }
        ?? [.tree(agentsFolder, isDeclared: false)],
      mcpServers: mcpServers(format: format, declared: declarations.mcpServers))
  }

  static func relativeComponents(_ path: String) -> [String]? {
    guard path.utf8.first != UInt8(ascii: "/") else { return nil }
    return path.unicodeScalars.split(separator: "/").map(String.init).filter { $0 != "." }
  }

  private static func skills(
    format: HarnessPluginFormat, declared: [String]?
  ) -> [DocumentPlace] {
    let standard = DocumentPlace.tree(skillsFolder, isDeclared: false)
    guard let declared else { return [standard, .rootSkill(unlessExists: skillsFolder)] }
    let places = documentPlaces(declared, folder: skillsFolder)
    guard format == .claude, !places.contains(.tree(skillsFolder, isDeclared: true)) else {
      return places
    }
    return [standard] + places
  }

  private static func documentPlaces(_ declared: [String], folder: String) -> [DocumentPlace] {
    declared.map {
      relativeComponents($0) == [folder] ? .tree(folder, isDeclared: true) : .declared($0)
    }
  }

  private static func mcpServers(
    format: HarnessPluginFormat, declared: [HarnessPluginDeclarations.MCPServers]?
  ) -> [MCPPlace] {
    let standard = MCPPlace.firstExisting(
      format == .claude ? [claudeMCPFile, mcpFile] : [mcpFile, claudeMCPFile])
    guard let declared else { return [standard] }
    let places = declared.map { declaration in
      switch declaration {
      case .path(let path): MCPPlace.declared(path)
      case .inline(let servers, let file): MCPPlace.inline(servers, definedIn: file)
      }
    }
    return format == .claude ? [standard] + places : places
  }
}
