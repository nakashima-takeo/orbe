import Foundation

struct HarnessStandaloneCounts: Equatable {
  let skills: Int
  let agents: Int
  let mcpServers: Int
  let hooks: Int

  init(view: HarnessExtensionCatalogView) {
    let user = view.userStandalone
    let repository = view.repositoryStandalone
    skills = Self.union(user.skills, repository?.skills) { $0.skill.name.rawValue }
    agents = Self.union(user.agents, repository?.agents) { $0.agent.name.rawValue }
    mcpServers = Self.union(user.mcpServers, repository?.mcpServers) { $0.server.name }
    hooks = user.hooks.count + (repository?.hooks.count ?? 0)
  }

  var total: Int { skills + agents + mcpServers + hooks }

  private static func union<Entry>(
    _ user: [Entry], _ repository: [Entry]?, name: (Entry) -> String
  ) -> Int {
    Set((user + (repository ?? [])).map(name)).count
  }
}

struct HarnessStandaloneModel: Equatable {
  let userPath: String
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
    let agents = builder.groupedSection(
      relation.arrange(
        user: user.agents, repository: repository?.agents ?? [], name: \.agent.name.rawValue,
        isValid: { $0.agent.validity == .valid })
    ) { builder, placed in
      placed.apply(to: builder.agent(placed.entry.agent))
    }
    let skills = builder.groupedSection(
      relation.arrange(
        user: user.skills, repository: repository?.skills ?? [], name: \.skill.name.rawValue,
        isValid: { $0.skill.validity == .valid })
    ) { builder, placed in
      placed.apply(to: builder.skill(placed.entry.skill))
    }
    items = HarnessExtensionPackageItems(
      skills: skills, agents: agents, mcpServers: mcpServers, hooks: hooks,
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
    view.skillsIncomplete || view.agentsIncomplete || view.mcpIncomplete || view.hooksIncomplete
  }

  private static func directoryText(_ path: String) -> String {
    let abbreviated = HarnessSettingsContext.abbreviateHomePath(path)
    return abbreviated.hasSuffix("/") ? abbreviated : abbreviated + "/"
  }
}

protocol HarnessStandaloneEntry {
  var isActive: Bool { get }
}

extension HarnessExtensionSkillEntry: HarnessStandaloneEntry {}
extension HarnessExtensionAgentEntry: HarnessStandaloneEntry {}
extension HarnessExtensionMCPServerEntry: HarnessStandaloneEntry {}
extension HarnessExtensionHookEntry: HarnessStandaloneEntry {}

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

struct HarnessStandaloneRelation {
  let isTrusted: Bool
  let l10n: LocalizationStore

  func arrange<Entry: HarnessStandaloneEntry>(
    user: [Entry], repository: [Entry], name: (Entry) -> String, isValid: (Entry) -> Bool
  ) -> [[HarnessStandalonePlaced<Entry>]] {
    let userByName = Dictionary(grouping: user, by: name)
    let repositoryByName = Dictionary(grouping: repository, by: name)
    let names = Set(userByName.keys).union(repositoryByName.keys).sorted {
      $0.utf8.lexicographicallyPrecedes($1.utf8)
    }
    return names.map { name in
      let users = userByName[name] ?? []
      let repos = repositoryByName[name] ?? []
      guard !users.isEmpty else {
        return repos.map { repositoryOnly($0, isValid: isValid($0)) }
      }
      let userBadge = badge(.settingsHarnessStandaloneUser)
      guard !repos.isEmpty else { return users.map { placed($0, [userBadge]) } }
      guard isTrusted else {
        return users.map {
          placed($0, [userBadge, badge(.settingsHarnessStandaloneBadgeCandidate, .waiting)])
        } + repos.map { repositoryOnly($0, isValid: isValid($0)) }
      }
      let overrides = repos.contains(where: isValid)
      let repositorySide = repos.map {
        placed(
          $0,
          [
            isValid($0)
              ? badge(.settingsHarnessStandaloneBadgeOverriding, .success)
              : badge(.settingsHarnessStandaloneRepo)
          ])
      }
      let userSide = users.map {
        placed($0, [overrides ? badge(.settingsHarnessStandaloneBadgeOverridden) : userBadge])
      }
      return !overrides && users.contains(where: isValid)
        ? userSide + repositorySide : repositorySide + userSide
    }
  }

  func hooks(
    user: [HarnessExtensionHookEntry], repository: [HarnessExtensionHookEntry]
  ) -> [HarnessStandalonePlaced<HarnessExtensionHookEntry>] {
    user.map { placed($0, [badge(.settingsHarnessStandaloneUser)]) }
      + repository.map { repositoryOnly($0, isValid: $0.handler.validity == .valid) }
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
