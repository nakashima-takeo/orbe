import Foundation

enum HarnessExtensionResolution<Value: Equatable & Sendable>: Equatable, Sendable {
  case available(Value)
  case unavailable(reason: String)
}

struct HarnessExtensionRuntimeSkill: Equatable, Sendable {
  let name: HarnessIdentifier.QualifiedName
  let source: HarnessExtensionSource
  let directoryPath: String
  var plugin: HarnessPluginContext?
  let description: String
  let body: String
  let overridesUser: Bool
}

struct HarnessExtensionRuntimeAgent: Equatable, Sendable {
  let name: HarnessIdentifier.QualifiedName
  let source: HarnessExtensionSource
  var plugin: HarnessPluginContext?
  let description: String
  let instructions: String?
  let overridesUser: Bool

  var identity: HarnessAgentIdentity {
    HarnessAgentIdentity(name: name.rawValue, source: source)
  }
}

struct HarnessExtensionRuntimeView: Equatable, Sendable {
  enum Kind: Equatable, Sendable {
    case skill
    case agent
  }

  struct PackageState: Equatable, Sendable {
    var isValid = true
    var skillsIncomplete = false
    var agentsIncomplete = false
    var skillNames: Set<String> = []
    var brokenSkillNames: Set<String> = []
    var collidedSkillNames: Set<String> = []
    var agentNames: Set<String> = []
    var brokenAgentNames: Set<String> = []
    var collidedAgentNames: Set<String> = []

    init(plugin: HarnessExtensionPlugin) {
      self.init(package: plugin.package)
      isValid = plugin.validity == .valid && plugin.package != nil
    }

    init(package: HarnessExtensionPackage?) {
      guard let package else { return }
      skillsIncomplete = package.skillsIncomplete
      agentsIncomplete = package.agentsIncomplete
      skillNames = Set(package.skills.map(\.name.localName))
      brokenSkillNames = Set(
        package.skills.filter { $0.validity == .invalid }.map(\.name.localName))
      collidedSkillNames = Set(
        package.skills.compactMap { skill in
          let name = skill.name.localName
          return skill.diagnostics.contains { $0.code == .skillNameCollision(name) } ? name : nil
        })
      agentNames = Set(package.agents.map(\.name.localName))
      collidedAgentNames = Set(
        package.agents.compactMap { agent in
          let name = agent.name.localName
          return agent.diagnostics.contains { $0.code == .agentNameCollision(name) } ? name : nil
        })
      brokenAgentNames = Set(
        package.agents.filter { $0.validity == .invalid }.map(\.name.localName))
    }

    func names(_ kind: Kind) -> Set<String> {
      kind == .skill ? skillNames : agentNames
    }

    func brokenNames(_ kind: Kind) -> Set<String> {
      kind == .skill ? brokenSkillNames : brokenAgentNames
    }

    func collidedNames(_ kind: Kind) -> Set<String> {
      kind == .skill ? collidedSkillNames : collidedAgentNames
    }

    func isIncomplete(_ kind: Kind) -> Bool {
      kind == .skill ? skillsIncomplete : agentsIncomplete
    }
  }

  struct RejectionIndex: Equatable, Sendable {
    let policy: HarnessExtensionCatalogPolicy
    let userStandalone: PackageState
    let repositoryStandalone: PackageState?
    let userPlugins: [String: PackageState]
    let repositoryPlugins: [String: PackageState]
    let userPluginsIncomplete: Bool
    let repositoryPluginsIncomplete: Bool
  }

  let skills: [HarnessExtensionRuntimeSkill]
  let agents: [HarnessExtensionRuntimeAgent]
  let mcpServers: [HarnessExtensionRuntimeMCPServer]
  let mcpConnectionNames: HarnessMCPConnectionNames
  let hooks: [HarnessExtensionRuntimeHook]
  let userRuntimeIncomplete: Bool
  let repositoryRuntimeIncomplete: Bool
  private let skillsByName: [String: HarnessExtensionRuntimeSkill]
  private let agentsByName: [String: HarnessExtensionRuntimeAgent]
  private let rejection: RejectionIndex

  init(
    skills: [HarnessExtensionRuntimeSkill],
    agents: [HarnessExtensionRuntimeAgent],
    mcp: HarnessExtensionCatalogResolver.MCPResolution,
    hooks: [HarnessExtensionRuntimeHook],
    userRuntimeIncomplete: Bool,
    repositoryRuntimeIncomplete: Bool,
    rejection: RejectionIndex
  ) {
    self.skills = skills.sorted { $0.name < $1.name }
    self.agents = agents.sorted { $0.name < $1.name }
    self.mcpServers = mcp.servers.sorted {
      $0.name.utf8.lexicographicallyPrecedes($1.name.utf8)
    }
    self.mcpConnectionNames = mcp.connectionNames
    self.hooks = hooks
    self.userRuntimeIncomplete = userRuntimeIncomplete
    self.repositoryRuntimeIncomplete = repositoryRuntimeIncomplete
    self.skillsByName = Dictionary(skills.map { ($0.name.rawValue, $0) }) { first, _ in first }
    self.agentsByName = Dictionary(agents.map { ($0.name.rawValue, $0) }) { first, _ in first }
    self.rejection = rejection
  }

  func resolveSkill(name: String) -> HarnessExtensionResolution<HarnessExtensionRuntimeSkill> {
    guard let qualified = HarnessIdentifier.parseSkillName(name) else {
      return .unavailable(reason: Self.invalidSkillNameReason(name))
    }
    if let skill = skillsByName[qualified.rawValue] { return .available(skill) }
    return .unavailable(reason: rejection.reason(for: qualified, kind: .skill))
  }

  func resolveAgentForStart(name: String) -> HarnessExtensionResolution<
    HarnessExtensionRuntimeAgent
  > {
    guard let qualified = HarnessIdentifier.parseAgentName(name) else {
      return .unavailable(reason: Self.invalidAgentNameReason(name))
    }
    if let agent = agentsByName[qualified.rawValue] { return .available(agent) }
    return .unavailable(reason: rejection.reason(for: qualified, kind: .agent))
  }

  func resolveAgentForResume(
    _ identity: HarnessAgentIdentity
  ) -> HarnessExtensionResolution<HarnessExtensionRuntimeAgent> {
    guard let qualified = HarnessIdentifier.parseAgentName(identity.name) else {
      return .unavailable(reason: Self.invalidAgentNameReason(identity.name))
    }
    if let plugin = qualified.plugin, rejection.policy.disabledPlugins.contains(plugin) {
      return .unavailable(reason: rejection.reason(for: qualified, kind: .agent))
    }
    if identity.source == .repository, let reason = rejection.untrustedRepositoryReason(qualified) {
      return .unavailable(reason: reason)
    }
    if let agent = agentsByName[qualified.rawValue] {
      guard agent.source == identity.source else {
        let label = HarnessExtensionDiagnostic.safeLabel(identity.name)
        return .unavailable(
          reason:
            "\(Self.layerName(identity.source))のエージェント「\(label)」は\(Self.layerName(agent.source))"
            + "の定義に切り替わっているため継続できません。")
      }
      return .available(agent)
    }
    return .unavailable(reason: rejection.reason(for: qualified, kind: .agent))
  }

  static func layerName(_ source: HarnessExtensionSource) -> String {
    source == .repository ? "リポジトリ層" : "ユーザー層"
  }

  static func invalidSkillNameReason(_ name: String) -> String {
    let label = HarnessExtensionDiagnostic.safeLabel(name)
    if HarnessIdentifier.isReservedStandaloneSkillName(name) {
      return "スキル名「\(label)」は予約されているため使用できません。"
    }
    return "スキル名「\(label)」が規約に違反しています。"
  }

  static func invalidAgentNameReason(_ name: String) -> String {
    "エージェント名「\(HarnessExtensionDiagnostic.safeLabel(name))」が規約に違反しています。"
  }
}

extension HarnessExtensionRuntimeView.RejectionIndex {
  typealias Kind = HarnessExtensionRuntimeView.Kind

  func reason(for name: HarnessIdentifier.QualifiedName, kind: Kind) -> String {
    let label =
      "\(kind == .skill ? "スキル" : "エージェント")「\(HarnessExtensionDiagnostic.safeLabel(name.rawValue))」"
    let local = name.localName
    guard let plugin = name.plugin else {
      if userStandalone.collidedNames(kind).contains(local)
        || repositoryStandalone?.collidedNames(kind).contains(local) == true
      {
        return "\(label)は同一コンテナ内で名前が衝突しているため利用できません。"
      }
      if userStandalone.brokenNames(kind).contains(local)
        || repositoryStandalone?.brokenNames(kind).contains(local) == true
      {
        return "\(label)の定義が不正なため利用できません。"
      }
      return incompleteOrAbsent(
        label,
        repository: repositoryStandalone?.isIncomplete(kind) ?? false,
        user: userStandalone.isIncomplete(kind), scope: "")
    }
    let pluginLabel = "プラグイン「\(HarnessExtensionDiagnostic.safeLabel(plugin))」"
    if policy.disabledPlugins.contains(plugin) {
      return "\(pluginLabel)は無効化されているため、\(label)は利用できません。"
    }
    if let repository = repositoryPlugins[plugin] {
      return repositoryPluginReason(
        repository, user: userPlugins[plugin], local: local, kind: kind,
        labels: (label, pluginLabel))
    }
    if let user = userPlugins[plugin] {
      guard user.isValid else {
        return "\(pluginLabel)が不正または読み込み上限で打ち切られたため、\(label)は利用できません。"
      }
      if user.collidedNames(kind).contains(local) {
        return "\(label)は同一コンテナ内で名前が衝突しているため利用できません。"
      }
      if user.brokenNames(kind).contains(local) { return "\(label)の定義が不正なため利用できません。" }
      return incompleteOrAbsent(
        label, repository: false, user: user.isIncomplete(kind), scope: "の\(pluginLabel)")
    }
    return incompleteOrAbsent(
      label, repository: repositoryPluginsIncomplete, user: userPluginsIncomplete,
      scope: "のプラグイン一覧")
  }

  func untrustedRepositoryReason(_ name: HarnessIdentifier.QualifiedName) -> String? {
    let label = HarnessExtensionDiagnostic.safeLabel(name.rawValue)
    switch policy {
    case .unavailable(let reason):
      let detail = HarnessExtensionDiagnostic.safeLabel(reason)
      return "設定を読み込めないため、リポジトリ層のエージェント「\(label)」は継続できません（\(detail)）。"
    case .available(let isTrusted, _, _):
      return isTrusted ? nil : "リポジトリが信頼されていないため、リポジトリ層のエージェント「\(label)」は継続できません。"
    }
  }

  private func repositoryPluginReason(
    _ repository: HarnessExtensionRuntimeView.PackageState,
    user: HarnessExtensionRuntimeView.PackageState?,
    local: String, kind: Kind, labels: (element: String, plugin: String)
  ) -> String {
    let (label, pluginLabel) = labels
    guard repository.isValid else {
      return "リポジトリ層の\(pluginLabel)が不正または読み込み上限で打ち切られたため、\(label)は利用できません"
        + "（ユーザー層の同名プラグインへは切り替えません）。"
    }
    if repository.collidedNames(kind).contains(local) {
      return "リポジトリ層の\(pluginLabel)にある\(label)は名前が衝突しているため利用できません。"
    }
    if repository.brokenNames(kind).contains(local) {
      return "リポジトリ層の\(pluginLabel)にある\(label)の定義が不正なため利用できません。"
    }
    let base = incompleteOrAbsent(
      label, repository: repository.isIncomplete(kind), user: false, scope: "の\(pluginLabel)")
    guard user?.names(kind).contains(local) == true else { return base }
    return "\(base.dropLast())（ユーザー層の同名プラグインの定義は使いません）。"
  }

  private func incompleteOrAbsent(
    _ label: String, repository: Bool, user: Bool, scope: String
  ) -> String {
    let layers: String
    switch (repository, user) {
    case (true, true): layers = "リポジトリ層とユーザー層"
    case (true, false): layers = "リポジトリ層"
    case (false, true): layers = "ユーザー層"
    case (false, false): return "\(label)が見つかりません。"
    }
    return "\(label)は\(layers)\(scope)の読み込みが不完全なため利用できません。"
  }
}

extension HarnessExtensionCatalogResolver {
  static func activePluginPackages(
    _ layers: LoadedLayers
  ) -> [(package: HarnessExtensionPackage, overridesUser: Bool)] {
    let userPlugins = pluginsByName(layers.user.plugins.plugins)
    let repositoryPlugins = pluginsByName(layers.repository?.plugins.plugins ?? [])
    let repositoryNames = repositoryPlugins.keys.sorted {
      $0.utf8.lexicographicallyPrecedes($1.utf8)
    }
    let registeredNames = layers.policy.registeredPlugins.map(\.id).filter {
      repositoryPlugins[$0] == nil
    }
    return (repositoryNames + registeredNames).compactMap { name in
      guard let plugin = repositoryPlugins[name] ?? userPlugins[name], plugin.validity == .valid,
        let package = plugin.package
      else { return nil }
      return (package, plugin.source == .repository && userPlugins[name] != nil)
    }
  }

  static func runtimeView(_ layers: LoadedLayers) -> HarnessExtensionRuntimeView {
    let repository = layers.repository
    let userPlugins = pluginsByName(layers.user.plugins.plugins)
    let repositoryPlugins = pluginsByName(repository?.plugins.plugins ?? [])
    var skills: [HarnessExtensionRuntimeSkill] = []
    var agents: [HarnessExtensionRuntimeAgent] = []
    for (package, overrides) in activePluginPackages(layers) {
      let plugin = package.plugin.map {
        HarnessPluginContext(
          name: $0, rootPath: package.resolvedRootPath,
          mcpServers: package.mcpServers.filter { $0.transport != nil }.map(\.identity))
      }
      skills += package.skills.compactMap {
        runtimeSkill($0, plugin: plugin, overridesUser: overrides)
      }
      agents += package.agents.compactMap {
        runtimeAgent($0, plugin: plugin, overridesUser: overrides)
      }
    }
    skills += standaloneSkills(user: layers.user.standalone, repository: repository?.standalone)
    agents += standaloneAgents(user: layers.user.standalone, repository: repository?.standalone)
    let rejection = HarnessExtensionRuntimeView.RejectionIndex(
      policy: layers.policy,
      userStandalone: .init(package: layers.user.standalone),
      repositoryStandalone: repository.map { .init(package: $0.standalone) },
      userPlugins: userPlugins.mapValues(HarnessExtensionRuntimeView.PackageState.init(plugin:)),
      repositoryPlugins: repositoryPlugins.mapValues(
        HarnessExtensionRuntimeView.PackageState.init(plugin:)),
      userPluginsIncomplete: layers.user.plugins.isListIncomplete,
      repositoryPluginsIncomplete: repository?.plugins.isListIncomplete ?? false)
    return HarnessExtensionRuntimeView(
      skills: skills, agents: agents, mcp: resolveMCP(layers), hooks: runtimeHooks(layers),
      userRuntimeIncomplete: layers.user.incomplete,
      repositoryRuntimeIncomplete: repository?.incomplete ?? false, rejection: rejection)
  }

  private static func standaloneSkills(
    user: HarnessExtensionPackage, repository: HarnessExtensionPackage?
  ) -> [HarnessExtensionRuntimeSkill] {
    let userNames = Set(user.skills.map(\.name))
    let fromRepository = (repository?.skills ?? []).compactMap {
      runtimeSkill($0, overridesUser: userNames.contains($0.name))
    }
    let overridden = Set(fromRepository.map(\.name))
    return fromRepository
      + user.skills.filter { !overridden.contains($0.name) }.compactMap {
        runtimeSkill($0, overridesUser: false)
      }
  }

  private static func standaloneAgents(
    user: HarnessExtensionPackage, repository: HarnessExtensionPackage?
  ) -> [HarnessExtensionRuntimeAgent] {
    let userNames = Set(user.agents.map(\.name))
    let fromRepository = (repository?.agents ?? []).compactMap {
      runtimeAgent($0, overridesUser: userNames.contains($0.name))
    }
    let overridden = Set(fromRepository.map(\.name))
    return fromRepository
      + user.agents.filter { !overridden.contains($0.name) }.compactMap {
        runtimeAgent($0, overridesUser: false)
      }
  }

  private static func runtimeSkill(
    _ skill: HarnessExtensionSkill, plugin: HarnessPluginContext? = nil, overridesUser: Bool
  ) -> HarnessExtensionRuntimeSkill? {
    guard skill.validity == .valid, let description = skill.description, let body = skill.body
    else { return nil }
    return HarnessExtensionRuntimeSkill(
      name: skill.name, source: skill.source, directoryPath: skill.directoryPath,
      plugin: plugin, description: description, body: body, overridesUser: overridesUser)
  }

  private static func runtimeAgent(
    _ agent: HarnessExtensionAgent, plugin: HarnessPluginContext? = nil, overridesUser: Bool
  ) -> HarnessExtensionRuntimeAgent? {
    guard agent.validity == .valid, let description = agent.description else { return nil }
    return HarnessExtensionRuntimeAgent(
      name: agent.name, source: agent.source, plugin: plugin, description: description,
      instructions: agent.instructions, overridesUser: overridesUser)
  }
}
