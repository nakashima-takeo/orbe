import Foundation

/// 単発の論理件数。スキル・役割・MCP サーバーは 2 層の同名を 1 件と数え、フックは 2 層を合算する。
struct HarnessStandaloneCounts: Equatable {
  let skills: Int
  let roles: Int
  let mcpServers: Int
  let hooks: Int

  init(view: HarnessExtensionCatalogView) {
    let user = view.userStandalone
    let repository = view.repositoryStandalone
    skills = Self.union(user.skills, repository?.skills) { $0.skill.name.rawValue }
    roles = Self.union(user.roles, repository?.roles) { $0.role.name.rawValue }
    mcpServers = Self.union(user.mcpServers, repository?.mcpServers) { $0.server.name }
    hooks = user.hooks.count + (repository?.hooks.count ?? 0)
  }

  var total: Int { skills + roles + mcpServers + hooks }

  private static func union<Entry>(
    _ user: [Entry], _ repository: [Entry]?, name: (Entry) -> String
  ) -> Int {
    Set((user + (repository ?? [])).map(name)).count
  }
}

/// 「ローカル単発」下段（配置と構成・単発の定義・診断）の表示データ。ユーザー層と `.orbe/` 直下の単発を、
/// 同名の組ごとに 2 層合成の優先側から並べ、2 層の関係を補助ピルと減光で示す。
struct HarnessStandaloneModel: Equatable {
  let userPath: String
  /// `nil` は対象未解決。
  let repositoryPath: String?
  let repositoryState: HarnessRepositoryTrustModel.State
  let counts: HarnessStandaloneCounts
  let items: HarnessExtensionPackageItems
  let isIncomplete: Bool
  let diagnostics: HarnessExtensionPreviewSection<HarnessExtensionDiagnosticItem>
  let collisions: HarnessExtensionPreviewSection<HarnessExtensionDiagnosticItem>
  let containsHiddenCharacters: Bool
  let hasTruncatedContent: Bool

  init(
    view: HarnessExtensionCatalogView, config: HarnessConfigSnapshot,
    target: HarnessRepositoryTarget?, l10n: LocalizationStore
  ) {
    let user = view.userStandalone
    let repository = view.repositoryStandalone
    userPath = Self.directoryText(user.resolvedRootPath)
    repositoryPath = target.map {
      Self.directoryText(HarnessExtensionPackageReader.joinedPath($0.worktreeRoot, ".orbe"))
    }
    repositoryState = HarnessRepositoryTrustModel.state(target: target, config: config)
    counts = HarnessStandaloneCounts(view: view)
    isIncomplete = [user, repository].contains { $0.map(Self.isIncomplete) == true }

    let relation = HarnessStandaloneRelation(
      isTrusted: view.repositoryTarget != nil && view.policy.isRepositoryTrusted, l10n: l10n)
    var builder = HarnessExtensionPreviewBuilder()
    let mcpServers = builder.groupedSection(
      relation.arrange(
        user: user.mcpServers, repository: repository?.mcpServers ?? [], name: \.server.name,
        isValid: { $0.server.validity == .valid })
    ) { builder, placed in
      placed.apply(
        to: builder.mcpServer(placed.entry.server, isConflicted: placed.entry.isConflicted))
    }
    let hooks = builder.section(
      relation.hooks(user: user.hooks, repository: repository?.hooks ?? [])
    ) { builder, placed in
      placed.apply(to: builder.hook(placed.entry.handler))
    }
    let roles = builder.groupedSection(
      relation.arrange(
        user: user.roles, repository: repository?.roles ?? [], name: \.role.name.rawValue,
        isValid: { $0.role.validity == .valid })
    ) { builder, placed in
      placed.apply(to: builder.role(placed.entry.role))
    }
    let skills = builder.groupedSection(
      relation.arrange(
        user: user.skills, repository: repository?.skills ?? [], name: \.skill.name.rawValue,
        isValid: { $0.skill.validity == .valid })
    ) { builder, placed in
      placed.apply(to: builder.skill(placed.entry.skill))
    }
    items = HarnessExtensionPackageItems(
      skills: skills, roles: roles, mcpServers: mcpServers, hooks: hooks,
      hooksNote: hooks.isEmpty ? nil : l10n.string(.settingsHarnessStandaloneHooksNote))

    let layerDiagnostics =
      view.layerDiagnostics.filter { $0.section == .root } + user.diagnostics
      + (repository?.diagnostics ?? [])
    diagnostics = builder.layerDiagnostics(layerDiagnostics)
    collisions = builder.diagnostics(
      view.mcpCollisions.filter { $0.sources.contains { $0.plugin == nil } }.map(\.diagnostic))
    containsHiddenCharacters = builder.containsHiddenCharacters
    hasTruncatedContent = builder.hasTruncatedContent
  }

  static func isIncomplete(_ view: HarnessExtensionStandaloneView) -> Bool {
    view.skillsIncomplete || view.rolesIncomplete || view.mcpIncomplete || view.hooksIncomplete
  }

  private static func directoryText(_ path: String) -> String {
    let abbreviated = HarnessSettingsContext.abbreviateHomePath(path)
    return abbreviated.hasSuffix("/") ? abbreviated : abbreviated + "/"
  }
}

/// 単発の要素。`isActive` は実行対象か（2 層合成・信頼・健全性・MCP サーバー名の衝突を解決済み）を示す。
protocol HarnessStandaloneEntry {
  var isActive: Bool { get }
}

extension HarnessExtensionSkillEntry: HarnessStandaloneEntry {}
extension HarnessExtensionRoleEntry: HarnessStandaloneEntry {}
extension HarnessExtensionMCPServerEntry: HarnessStandaloneEntry {}
extension HarnessExtensionHookEntry: HarnessStandaloneEntry {}

/// 単発 1 件と、その 2 層の関係を示す補助ピル。実行対象でない要素は減光する。
struct HarnessStandalonePlaced<Entry: HarnessStandaloneEntry> {
  let entry: Entry
  let badges: [HarnessExtensionBadge]

  var isInactive: Bool { !entry.isActive }

  func apply(to item: HarnessExtensionMCPItem) -> HarnessExtensionMCPItem {
    var item = item
    item.badges = badges
    item.isInactive = isInactive
    return item
  }

  func apply(to item: HarnessExtensionHookItem) -> HarnessExtensionHookItem {
    var item = item
    item.badges = badges
    item.isInactive = isInactive
    return item
  }

  func apply(to item: HarnessExtensionDocumentItem) -> HarnessExtensionDocumentItem {
    var item = item
    item.badges = badges
    item.isInactive = isInactive
    return item
  }
}

/// 単発の 2 層合成の規則（信頼済みリポジトリ層の有効な定義だけが同名のユーザー層を上書きし、破損時は
/// ユーザー層が残る。フックは上書きせず合算する）を、並び順と補助ピルへ反映する。
/// 減光は要素の実行可否に従う。
struct HarnessStandaloneRelation {
  let isTrusted: Bool
  let l10n: LocalizationStore

  /// 名前の生 UTF-8 昇順の組。組の中は 2 層合成の優先側を先に置く。
  func arrange<Entry: HarnessStandaloneEntry>(
    user: [Entry], repository: [Entry], name: (Entry) -> String, isValid: (Entry) -> Bool
  ) -> [[HarnessStandalonePlaced<Entry>]] {
    let userByName = Dictionary(
      user.map { (name($0), $0) }, uniquingKeysWith: { first, _ in first })
    let repositoryByName = Dictionary(
      repository.map { (name($0), $0) }, uniquingKeysWith: { first, _ in first })
    let names = Set(userByName.keys).union(repositoryByName.keys).sorted {
      $0.utf8.lexicographicallyPrecedes($1.utf8)
    }
    return names.map { name in
      switch (userByName[name], repositoryByName[name]) {
      case (let user?, let repository?): pair(user: user, repository: repository, isValid: isValid)
      case (let user?, nil): [placed(user, [badge(.settingsHarnessStandaloneUser)])]
      case (nil, let repository?): [repositoryOnly(repository, isValid: isValid(repository))]
      case (nil, nil): []
      }
    }
  }

  /// ユーザー層（定義順）→ リポジトリ層（定義順）。実行時の合算順と同じ。
  func hooks(
    user: [HarnessExtensionHookEntry], repository: [HarnessExtensionHookEntry]
  ) -> [HarnessStandalonePlaced<HarnessExtensionHookEntry>] {
    user.map { placed($0, [badge(.settingsHarnessStandaloneUser)]) }
      + repository.map { repositoryOnly($0, isValid: $0.handler.validity == .valid) }
  }

  private func pair<Entry: HarnessStandaloneEntry>(
    user: Entry, repository: Entry, isValid: (Entry) -> Bool
  ) -> [HarnessStandalonePlaced<Entry>] {
    guard isTrusted else {
      return [
        placed(
          user,
          [
            badge(.settingsHarnessStandaloneUser),
            badge(.settingsHarnessStandaloneBadgeCandidate, .waiting),
          ]),
        placed(repository, [badge(.settingsHarnessStandaloneBadgeUntrusted, .waiting)]),
      ]
    }
    if isValid(repository) {
      return [
        placed(repository, [badge(.settingsHarnessStandaloneBadgeOverriding, .success)]),
        placed(user, [badge(.settingsHarnessStandaloneBadgeOverridden)]),
      ]
    }
    let userSide = placed(user, [badge(.settingsHarnessStandaloneUser)])
    let repositorySide = placed(repository, [badge(.settingsHarnessStandaloneRepo)])
    return isValid(user) ? [userSide, repositorySide] : [repositorySide, userSide]
  }

  private func repositoryOnly<Entry: HarnessStandaloneEntry>(
    _ entry: Entry, isValid: Bool
  ) -> HarnessStandalonePlaced<Entry> {
    guard isTrusted else {
      return placed(entry, [badge(.settingsHarnessStandaloneBadgeUntrusted, .waiting)])
    }
    return placed(entry, [badge(.settingsHarnessStandaloneRepo, isValid ? .success : .plain)])
  }

  private func placed<Entry: HarnessStandaloneEntry>(
    _ entry: Entry, _ badges: [HarnessExtensionBadge]
  ) -> HarnessStandalonePlaced<Entry> {
    HarnessStandalonePlaced(entry: entry, badges: badges)
  }

  private func badge(
    _ key: L10nKey, _ tone: HarnessExtensionPill.Tone = .plain
  ) -> HarnessExtensionBadge {
    HarnessExtensionBadge(text: l10n.string(key), tone: tone)
  }
}
