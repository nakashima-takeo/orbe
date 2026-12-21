import Foundation

enum HarnessExtensionResolution<Value: Equatable & Sendable>: Equatable, Sendable {
  case available(Value)
  case unavailable(reason: String)
}

struct HarnessExtensionRuntimeSkill: Equatable, Sendable {
  let name: HarnessIdentifier.QualifiedName
  let source: HarnessRoleSource
  let directoryPath: String
  let description: String
  let body: String
  let overridesUser: Bool
}

struct HarnessExtensionRuntimeRole: Equatable, Sendable {
  let name: HarnessIdentifier.QualifiedName
  let source: HarnessRoleSource
  let description: String
  /// 非 `nil` のときだけ子システムプロンプトへ追記する。
  let instructions: String?
  let overridesUser: Bool

  var identity: HarnessRoleIdentity {
    HarnessRoleIdentity(name: name.rawValue, source: source)
  }
}

/// 実行エンジン・`/` 補完向けの実行用ビュー。第 1 フェーズの読込結果だけから構築する。
struct HarnessExtensionRuntimeView: Equatable, Sendable {
  enum Kind: Equatable, Sendable {
    case skill
    case role
  }

  /// 拒否理由の判定に使う、パッケージ内の要素名と健全性。
  struct PackageState: Equatable, Sendable {
    var isValid = true
    var skillsIncomplete = false
    var rolesIncomplete = false
    var skillNames: Set<String> = []
    var brokenSkillNames: Set<String> = []
    var roleNames: Set<String> = []
    var brokenRoleNames: Set<String> = []

    init(plugin: HarnessExtensionPlugin) {
      self.init(package: plugin.package)
      isValid = plugin.validity == .valid && plugin.package != nil
    }

    init(package: HarnessExtensionPackage?) {
      guard let package else { return }
      skillsIncomplete = package.skillsIncomplete
      rolesIncomplete = package.rolesIncomplete
      skillNames = Set(package.skills.map(\.name.localName))
      brokenSkillNames = Set(
        package.skills.filter { $0.validity == .invalid }.map(\.name.localName))
      roleNames = Set(package.roles.map(\.name.localName))
      brokenRoleNames = Set(package.roles.filter { $0.validity == .invalid }.map(\.name.localName))
    }

    func names(_ kind: Kind) -> Set<String> {
      kind == .skill ? skillNames : roleNames
    }

    func brokenNames(_ kind: Kind) -> Set<String> {
      kind == .skill ? brokenSkillNames : brokenRoleNames
    }

    func isIncomplete(_ kind: Kind) -> Bool {
      kind == .skill ? skillsIncomplete : rolesIncomplete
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

  /// 修飾名の生 UTF-8 昇順。
  let skills: [HarnessExtensionRuntimeSkill]
  /// 修飾名の生 UTF-8 昇順。
  let roles: [HarnessExtensionRuntimeRole]
  /// 2 層合成と衝突除外を経た外部 MCP サーバー（サーバー名の生 UTF-8 昇順）。
  let mcpServers: [HarnessExtensionRuntimeMCPServer]
  let mcpCollisions: [HarnessExtensionMCPCollision]
  /// 実行順（ユーザー層単発 → 信頼済みリポジトリ層単発 → プラグイン名の生 UTF-8 昇順）。各パッケージ内は定義順。
  let hooks: [HarnessExtensionRuntimeHook]
  let userRuntimeIncomplete: Bool
  let repositoryRuntimeIncomplete: Bool
  private let skillsByName: [String: HarnessExtensionRuntimeSkill]
  private let rolesByName: [String: HarnessExtensionRuntimeRole]
  private let rejection: RejectionIndex

  init(
    skills: [HarnessExtensionRuntimeSkill],
    roles: [HarnessExtensionRuntimeRole],
    mcp: HarnessExtensionCatalogResolver.MCPResolution,
    hooks: [HarnessExtensionRuntimeHook],
    userRuntimeIncomplete: Bool,
    repositoryRuntimeIncomplete: Bool,
    rejection: RejectionIndex
  ) {
    self.skills = skills.sorted { $0.name < $1.name }
    self.roles = roles.sorted { $0.name < $1.name }
    self.mcpServers = mcp.servers
    self.mcpCollisions = mcp.collisions
    self.hooks = hooks
    self.userRuntimeIncomplete = userRuntimeIncomplete
    self.repositoryRuntimeIncomplete = repositoryRuntimeIncomplete
    self.skillsByName = Dictionary(skills.map { ($0.name.rawValue, $0) }) { first, _ in first }
    self.rolesByName = Dictionary(roles.map { ($0.name.rawValue, $0) }) { first, _ in first }
    self.rejection = rejection
  }

  func resolveSkill(name: String) -> HarnessExtensionResolution<HarnessExtensionRuntimeSkill> {
    guard let qualified = HarnessIdentifier.parseSkillName(name) else {
      return .unavailable(reason: Self.invalidSkillNameReason(name))
    }
    if let skill = skillsByName[qualified.rawValue] { return .available(skill) }
    return .unavailable(reason: rejection.reason(for: qualified, kind: .skill))
  }

  func resolveRoleForStart(name: String) -> HarnessExtensionResolution<HarnessExtensionRuntimeRole>
  {
    guard let qualified = HarnessIdentifier.parseRoleName(name) else {
      return .unavailable(reason: Self.invalidRoleNameReason(name))
    }
    if let role = rolesByName[qualified.rawValue] { return .available(role) }
    return .unavailable(reason: rejection.reason(for: qualified, kind: .role))
  }

  /// 起動時の所属層に固定して継続する。別の層の同名定義へは切り替えない。
  func resolveRoleForResume(
    _ identity: HarnessRoleIdentity
  ) -> HarnessExtensionResolution<HarnessExtensionRuntimeRole> {
    guard let qualified = HarnessIdentifier.parseRoleName(identity.name) else {
      return .unavailable(reason: Self.invalidRoleNameReason(identity.name))
    }
    if let plugin = qualified.plugin, rejection.policy.disabledPlugins.contains(plugin) {
      return .unavailable(reason: rejection.reason(for: qualified, kind: .role))
    }
    if identity.source == .repository, let reason = rejection.untrustedRepositoryReason(qualified) {
      return .unavailable(reason: reason)
    }
    if let role = rolesByName[qualified.rawValue] {
      guard role.source == identity.source else {
        let label = HarnessExtensionDiagnostic.safeLabel(identity.name)
        return .unavailable(
          reason: "\(Self.layerName(identity.source))の役割「\(label)」は\(Self.layerName(role.source))"
            + "の定義に切り替わっているため継続できません。")
      }
      return .available(role)
    }
    return .unavailable(reason: rejection.reason(for: qualified, kind: .role))
  }

  static func layerName(_ source: HarnessRoleSource) -> String {
    source == .repository ? "リポジトリ層" : "ユーザー層"
  }

  /// 字句規約に違反するスキル名を走査前に拒否する理由。
  static func invalidSkillNameReason(_ name: String) -> String {
    let label = HarnessExtensionDiagnostic.safeLabel(name)
    if HarnessIdentifier.isReservedStandaloneSkillName(name) {
      return "スキル名「\(label)」は予約されているため使用できません。"
    }
    return "スキル名「\(label)」が規約に違反しています。"
  }

  /// 字句規約に違反する役割名を走査前に拒否する理由。
  static func invalidRoleNameReason(_ name: String) -> String {
    "役割名「\(HarnessExtensionDiagnostic.safeLabel(name))」が規約に違反しています。"
  }
}

extension HarnessExtensionRuntimeView.RejectionIndex {
  typealias Kind = HarnessExtensionRuntimeView.Kind

  /// 無効化 → 信頼済みリポジトリの破損プラグイン → 同プラグイン内の破損・不在 → 定義の破損 → 読込不完全 → 不在の順。
  func reason(for name: HarnessIdentifier.QualifiedName, kind: Kind) -> String {
    let label =
      "\(kind == .skill ? "スキル" : "役割")「\(HarnessExtensionDiagnostic.safeLabel(name.rawValue))」"
    let local = name.localName
    guard let plugin = name.plugin else {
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
      if user.brokenNames(kind).contains(local) { return "\(label)の定義が不正なため利用できません。" }
      return incompleteOrAbsent(
        label, repository: false, user: user.isIncomplete(kind), scope: "の\(pluginLabel)")
    }
    return incompleteOrAbsent(
      label, repository: repositoryPluginsIncomplete, user: userPluginsIncomplete,
      scope: "のプラグイン一覧")
  }

  /// リポジトリ層の定義を使えない理由（設定を読み込めない・未信頼）。信頼済みなら `nil`。
  func untrustedRepositoryReason(_ name: HarnessIdentifier.QualifiedName) -> String? {
    let label = HarnessExtensionDiagnostic.safeLabel(name.rawValue)
    switch policy {
    case .unavailable(let reason):
      let detail = HarnessExtensionDiagnostic.safeLabel(reason)
      return "設定を読み込めないため、リポジトリ層の役割「\(label)」は継続できません（\(detail)）。"
    case .available(let isTrusted, _):
      return isTrusted ? nil : "リポジトリが信頼されていないため、リポジトリ層の役割「\(label)」は継続できません。"
    }
  }

  /// 信頼済みリポジトリ層のプラグインは、破損や打切りがあってもユーザー層の同名プラグインへ切り替えず、要素も統合しない。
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
  /// 実行対象のプラグインのパッケージ。信頼済みリポジトリ層の同名プラグインはユーザー層を丸ごと置き換え、破損や
  /// 打切りでもユーザー層へ戻さない。
  static func activePluginPackages(
    _ layers: LoadedLayers
  ) -> [(package: HarnessExtensionPackage, overridesUser: Bool)] {
    let userPlugins = pluginsByName(layers.user.plugins.plugins)
    let repositoryPlugins = pluginsByName(layers.repository?.plugins.plugins ?? [])
    var packages: [(package: HarnessExtensionPackage, overridesUser: Bool)] = []
    for name in Set(userPlugins.keys).union(repositoryPlugins.keys) {
      guard let plugin = repositoryPlugins[name] ?? userPlugins[name], plugin.validity == .valid,
        let package = plugin.package
      else { continue }
      packages.append((package, plugin.source == .repository && userPlugins[name] != nil))
    }
    return packages
  }

  /// 第 1 フェーズの読込結果（`user`・`repository`）と無効化プラグイン名だけから構築する。
  static func runtimeView(_ layers: LoadedLayers) -> HarnessExtensionRuntimeView {
    let repository = layers.repository
    let userPlugins = pluginsByName(layers.user.plugins.plugins)
    let repositoryPlugins = pluginsByName(repository?.plugins.plugins ?? [])
    let packages = activePluginPackages(layers)
    var skills = packages.flatMap { package, overrides in
      package.skills.compactMap { runtimeSkill($0, overridesUser: overrides) }
    }
    var roles = packages.flatMap { package, overrides in
      package.roles.compactMap { runtimeRole($0, overridesUser: overrides) }
    }
    skills += standaloneSkills(user: layers.user.standalone, repository: repository?.standalone)
    roles += standaloneRoles(user: layers.user.standalone, repository: repository?.standalone)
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
      skills: skills, roles: roles, mcp: resolveMCP(layers), hooks: runtimeHooks(layers),
      userRuntimeIncomplete: layers.user.incomplete,
      repositoryRuntimeIncomplete: repository?.incomplete ?? false, rejection: rejection)
  }

  /// 信頼済みリポジトリ層の有効な単発定義だけが同名のユーザー層定義を上書きする（破損時はユーザー層を残す）。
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

  private static func standaloneRoles(
    user: HarnessExtensionPackage, repository: HarnessExtensionPackage?
  ) -> [HarnessExtensionRuntimeRole] {
    let userNames = Set(user.roles.map(\.name))
    let fromRepository = (repository?.roles ?? []).compactMap {
      runtimeRole($0, overridesUser: userNames.contains($0.name))
    }
    let overridden = Set(fromRepository.map(\.name))
    return fromRepository
      + user.roles.filter { !overridden.contains($0.name) }.compactMap {
        runtimeRole($0, overridesUser: false)
      }
  }

  private static func runtimeSkill(
    _ skill: HarnessExtensionSkill, overridesUser: Bool
  ) -> HarnessExtensionRuntimeSkill? {
    guard skill.validity == .valid, let description = skill.description, let body = skill.body
    else { return nil }
    return HarnessExtensionRuntimeSkill(
      name: skill.name, source: skill.source, directoryPath: skill.directoryPath,
      description: description, body: body, overridesUser: overridesUser)
  }

  private static func runtimeRole(
    _ role: HarnessExtensionRole, overridesUser: Bool
  ) -> HarnessExtensionRuntimeRole? {
    guard role.validity == .valid, let description = role.description else { return nil }
    return HarnessExtensionRuntimeRole(
      name: role.name, source: role.source, description: description,
      instructions: role.instructions, overridesUser: overridesUser)
  }
}
