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
    case inline([String: HarnessJSONValue])
  }

  var skills: [String]?
  var agents: [String]?
  var mcpServers: [MCPServers]?
}

struct HarnessPackageLayout: Equatable, Sendable {
  enum DocumentPlace: Equatable, Sendable {
    case tree(String, declaredIn: String?)
    case declared(String, in: String)
    case rootSkill(unlessExists: String)
  }

  enum MCPPlace: Equatable, Sendable {
    case firstExisting([String])
    case declared(String, in: String)
    case inline([String: HarnessJSONValue], definedIn: String)
  }

  static let skillsFolder = "skills"
  static let agentsFolder = "agents"
  static let mcpFile = "mcp.json"
  static let claudeMCPFile = ".mcp.json"

  private static let standardSkills = DocumentPlace.tree(skillsFolder, declaredIn: nil)
  private static let standardAgents = DocumentPlace.tree(agentsFolder, declaredIn: nil)
  private static let rootSkill = DocumentPlace.rootSkill(unlessExists: skillsFolder)

  static let standalone = HarnessPackageLayout(
    skills: [standardSkills], agents: [standardAgents], mcpServers: [.firstExisting([mcpFile])],
    mayHoldOtherToolHooks: false)

  let skills: [DocumentPlace]
  let agents: [DocumentPlace]
  let mcpServers: [MCPPlace]
  let mayHoldOtherToolHooks: Bool

  static func plugin(
    format selected: HarnessPluginFormat?, declarations: HarnessPluginDeclarations
  ) -> HarnessPackageLayout {
    let format = selected ?? .claude
    return HarnessPackageLayout(
      skills: skills(format: format, declared: declarations.skills),
      agents: declarations.agents.map {
        documentPlaces($0, folder: agentsFolder, manifest: format.manifestPath)
      } ?? [standardAgents],
      mcpServers: mcpServers(format: format, declared: declarations.mcpServers),
      mayHoldOtherToolHooks: selected == .claude || selected == .cursor)
  }

  static func relativeComponents(_ path: String) -> [String]? {
    guard path.utf8.first != UInt8(ascii: "/") else { return nil }
    return path.unicodeScalars.split(separator: "/").map(String.init).filter { $0 != "." }
  }

  private static func skills(
    format: HarnessPluginFormat, declared: [String]?
  ) -> [DocumentPlace] {
    guard let declared else { return [standardSkills, rootSkill] }
    let manifest = format.manifestPath
    let places = documentPlaces(declared, folder: skillsFolder, manifest: manifest)
    let declaredTree = DocumentPlace.tree(skillsFolder, declaredIn: manifest)
    if places.contains(declaredTree) {
      return [declaredTree] + places.filter { $0 != declaredTree }
    }
    return format == .claude ? [standardSkills] + places : places
  }

  private static func documentPlaces(
    _ declared: [String], folder: String, manifest: String
  ) -> [DocumentPlace] {
    declared.map {
      relativeComponents($0) == [folder]
        ? .tree(folder, declaredIn: manifest) : .declared($0, in: manifest)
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
      case .path(let path): MCPPlace.declared(path, in: format.manifestPath)
      case .inline(let servers): MCPPlace.inline(servers, definedIn: format.manifestPath)
      }
    }
    return format == .claude ? [standard] + places : places
  }
}
