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

  let definedIn: String
  var skills: [String]?
  var agents: [String]?
  var mcpServers: [MCPServers]?
  var listsEverySkill = false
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

  private enum DocumentFolder: String {
    case skills
    case agents
  }

  static let skillsFolder = DocumentFolder.skills.rawValue
  static let agentsFolder = DocumentFolder.agents.rawValue
  static let mcpFile = "mcp.json"
  static let claudeMCPFile = ".mcp.json"

  private static let standardSkills = DocumentPlace.tree(skillsFolder, declaredIn: nil)
  private static let standardAgents = DocumentPlace.tree(agentsFolder, declaredIn: nil)
  private static let rootSkill = DocumentPlace.rootSkill(unlessExists: skillsFolder)

  static let standalone = HarnessPackageLayout(
    skills: [standardSkills], agents: [standardAgents], mcpServers: [.firstExisting([mcpFile])],
    mayHoldOtherToolHooks: false)

  static let undeclaredPlugin = HarnessPackageLayout(
    skills: [standardSkills, rootSkill], agents: [standardAgents],
    mcpServers: [.firstExisting([claudeMCPFile, mcpFile])], mayHoldOtherToolHooks: false)

  let skills: [DocumentPlace]
  let agents: [DocumentPlace]
  let mcpServers: [MCPPlace]
  let mayHoldOtherToolHooks: Bool

  static func plugin(
    format: HarnessPluginFormat, declarations: HarnessPluginDeclarations,
    supplement: HarnessPluginDeclarations? = nil
  ) -> HarnessPackageLayout {
    let addedSkills = supplement.flatMap { documentPlaces($0.skills, .skills, $0.definedIn) } ?? []
    let addedAgents = supplement.flatMap { documentPlaces($0.agents, .agents, $0.definedIn) } ?? []
    let listsEverySkill = declarations.listsEverySkill || supplement?.listsEverySkill == true
    return HarnessPackageLayout(
      skills: skills(format: format, declarations, readsStandardFolder: !listsEverySkill)
        + addedSkills,
      agents: (documentPlaces(declarations.agents, .agents, declarations.definedIn)
        ?? [standardAgents]) + addedAgents,
      mcpServers: mcpServers(format: format, declarations),
      mayHoldOtherToolHooks: format == .claude || format == .cursor)
  }

  static func relativeComponents(_ path: String) -> [String]? {
    guard path.utf8.first != UInt8(ascii: "/") else { return nil }
    return path.unicodeScalars.split(separator: "/").map(String.init).filter { $0 != "." }
  }

  private static func skills(
    format: HarnessPluginFormat, _ declarations: HarnessPluginDeclarations,
    readsStandardFolder: Bool
  ) -> [DocumentPlace] {
    let manifest = declarations.definedIn
    guard let places = documentPlaces(declarations.skills, .skills, manifest) else {
      return readsStandardFolder ? [standardSkills, rootSkill] : []
    }
    let declaredTree = DocumentPlace.tree(skillsFolder, declaredIn: manifest)
    if places.contains(declaredTree) {
      return [declaredTree] + places.filter { $0 != declaredTree }
    }
    return format == .claude && readsStandardFolder ? [standardSkills] + places : places
  }

  private static func documentPlaces(
    _ declared: [String]?, _ folder: DocumentFolder, _ manifest: String
  ) -> [DocumentPlace]? {
    declared?.map {
      relativeComponents($0) == [folder.rawValue]
        ? .tree(folder.rawValue, declaredIn: manifest) : .declared($0, in: manifest)
    }
  }

  private static func mcpServers(
    format: HarnessPluginFormat, _ declarations: HarnessPluginDeclarations
  ) -> [MCPPlace] {
    let standard = MCPPlace.firstExisting(
      format == .claude ? [claudeMCPFile, mcpFile] : [mcpFile, claudeMCPFile])
    guard let declared = declarations.mcpServers else { return [standard] }
    let places = declared.map { declaration in
      switch declaration {
      case .path(let path): MCPPlace.declared(path, in: declarations.definedIn)
      case .inline(let servers): MCPPlace.inline(servers, definedIn: declarations.definedIn)
      }
    }
    return format == .claude ? [standard] + places : places
  }
}
