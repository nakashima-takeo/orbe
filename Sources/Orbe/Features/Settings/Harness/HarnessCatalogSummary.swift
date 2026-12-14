import Foundation

/// バックグラウンド走査へ渡すカタログ件数集計リクエスト。
struct HarnessCatalogScanRequest: Sendable {
  let userRoot: URL
  let repositoryTarget: HarnessRepositoryTarget?
  let tabCwd: String?
  let workspaceRootPath: String
  let workspaceId: UUID
  let configSnapshot: HarnessConfigSnapshot
}

/// 設定パレット root の「スキル」「役割」行へ出す軽量な件数サマリ。
struct HarnessCatalogSummary: Equatable, Sendable {
  let isConfigAvailable: Bool
  let untrustedSkillCount: Int
  let invalidSkillCount: Int
  let skippedSkillCount: Int
  let hasIncompleteSkills: Bool
  let untrustedRoleCount: Int
  let invalidRoleCount: Int
  let skippedRoleCount: Int
  let hasIncompleteRoles: Bool

  init(
    isConfigAvailable: Bool,
    untrustedSkillCount: Int = 0,
    invalidSkillCount: Int = 0,
    skippedSkillCount: Int = 0,
    hasIncompleteSkills: Bool = false,
    untrustedRoleCount: Int = 0,
    invalidRoleCount: Int = 0,
    skippedRoleCount: Int = 0,
    hasIncompleteRoles: Bool = false
  ) {
    self.isConfigAvailable = isConfigAvailable
    self.untrustedSkillCount = untrustedSkillCount
    self.invalidSkillCount = invalidSkillCount
    self.skippedSkillCount = skippedSkillCount
    self.hasIncompleteSkills = hasIncompleteSkills
    self.untrustedRoleCount = untrustedRoleCount
    self.invalidRoleCount = invalidRoleCount
    self.skippedRoleCount = skippedRoleCount
    self.hasIncompleteRoles = hasIncompleteRoles
  }

  init(from full: HarnessCatalogFullView) {
    self.isConfigAvailable = full.isConfigAvailable
    self.untrustedSkillCount = full.untrustedSkillCount
    self.invalidSkillCount = full.invalidSkillCount
    self.skippedSkillCount = full.skippedRepositorySkills.count
    self.hasIncompleteSkills = full.repositorySkillsContentIncomplete || full.userSkillsIncomplete
    self.untrustedRoleCount = full.untrustedRoleCount
    self.invalidRoleCount = full.invalidRoleCount
    self.skippedRoleCount = full.skippedRepositoryRoles.count
    self.hasIncompleteRoles = full.repositoryRolesContentIncomplete || full.userRolesIncomplete
  }

  private struct DetailCounts {
    let untrusted: Int
    let invalid: Int
    let skipped: Int
    let incomplete: Bool
  }

  func skillsRootDetail(l10n: LocalizationStore) -> String? {
    Self.formatRootDetail(
      isConfigAvailable: isConfigAvailable,
      counts: DetailCounts(
        untrusted: untrustedSkillCount,
        invalid: invalidSkillCount,
        skipped: skippedSkillCount,
        incomplete: hasIncompleteSkills),
      l10n: l10n)
  }

  func rolesRootDetail(l10n: LocalizationStore) -> String? {
    Self.formatRootDetail(
      isConfigAvailable: isConfigAvailable,
      counts: DetailCounts(
        untrusted: untrustedRoleCount,
        invalid: invalidRoleCount,
        skipped: skippedRoleCount,
        incomplete: hasIncompleteRoles),
      l10n: l10n)
  }

  private static func formatRootDetail(
    isConfigAvailable: Bool,
    counts: DetailCounts,
    l10n: LocalizationStore
  ) -> String? {
    guard isConfigAvailable else {
      return l10n.string(.settingsHarnessCatDbUnavailShort)
    }
    var parts: [String] = []
    if counts.untrusted > 0 {
      parts.append(l10n.format(.settingsHarnessCatCountUntrusted, counts.untrusted))
    }
    if counts.invalid > 0 {
      parts.append(l10n.format(.settingsHarnessCatCountInvalid, counts.invalid))
    }
    if counts.skipped > 0 {
      parts.append(l10n.format(.settingsHarnessCatCountSkipped, counts.skipped))
    }
    if parts.isEmpty && counts.incomplete {
      return l10n.string(.settingsHarnessCatPartialUnread)
    }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }
}

/// 設定パレット 1 開封につき最大 1 回のバックグラウンド件数集計と世代管理を担うセッション。
@MainActor
final class HarnessCatalogSummarySession {
  private var activeTask: Task<Void, Never>?
  private var hasStarted = false
  private var generation: UInt64 = 0
  private(set) var summary: HarnessCatalogSummary?
  var onChange: (() -> Void)?

  deinit {
    activeTask?.cancel()
  }

  func startInitialLoadIfNeeded(
    request: HarnessCatalogScanRequest,
    loader: @escaping @Sendable (HarnessCatalogScanRequest) async -> HarnessCatalogSummary
  ) {
    guard !hasStarted else { return }
    hasStarted = true
    generation &+= 1
    let targetGeneration = generation
    activeTask = Task { @MainActor [weak self] in
      let loaded = await loader(request)
      guard let self, !Task.isCancelled, self.generation == targetGeneration else { return }
      self.activeTask = nil
      if self.summary != loaded {
        self.summary = loaded
        self.onChange?()
      }
    }
  }

  func update(from full: HarnessCatalogFullView) {
    update(summary: HarnessCatalogSummary(from: full))
  }

  func update(summary next: HarnessCatalogSummary) {
    activeTask?.cancel()
    activeTask = nil
    hasStarted = true
    generation &+= 1
    if summary != next {
      summary = next
      onChange?()
    }
  }

  func cancel() {
    activeTask?.cancel()
    activeTask = nil
    generation &+= 1
  }
}

/// 設定パレット 1 インスタンスごとのハーネス可変状態（非同期件数セッション・入口配列）を所有する。
@MainActor
final class HarnessSettingsSession {
  let context: HarnessSettingsContext
  let catalogSummary = HarnessCatalogSummarySession()
  private(set) lazy var entries: [SettingsSubpaletteEntry] = makeEntries()

  init(context: HarnessSettingsContext) {
    self.context = context
  }

  func startInitialCatalogScan() {
    let request = HarnessCatalogScanRequest(
      userRoot: context.userRoot,
      repositoryTarget: context.repositoryTarget,
      tabCwd: context.tabCwd,
      workspaceRootPath: context.workspaceRootPath,
      workspaceId: context.workspaceId,
      configSnapshot: context.configStore.snapshot())
    catalogSummary.startInitialLoadIfNeeded(
      request: request, loader: context.loadCatalogSummaryAsync)
  }

  func cancelBackgroundTasks() {
    catalogSummary.cancel()
  }

  private func makeEntries() -> [SettingsSubpaletteEntry] {
    let ctx = context
    let summary = catalogSummary
    return [
      SettingsSubpaletteEntry(
        id: .harnessInstructions,
        labelKey: .settingsHarnessInstructionsLabel,
        makeController: { host in
          HarnessInstructionsSubpaletteController(context: ctx, host: host)
        }
      ),
      SettingsSubpaletteEntry(
        id: .harnessSharedRules,
        labelKey: .settingsHarnessSharedRulesLabel,
        makeController: { host in
          HarnessSharedRulesSubpaletteController(context: ctx, host: host)
        }
      ),
      SettingsSubpaletteEntry(
        id: .harnessSkills,
        labelKey: .settingsHarnessSkillsLabel,
        detail: Self.makeCatalogDetail(summary: summary, configStore: ctx.configStore) {
          $0.skillsRootDetail(l10n: $1)
        },
        makeController: { host in
          HarnessSkillsSubpaletteController(
            context: ctx, summarySession: summary, host: host)
        }
      ),
      SettingsSubpaletteEntry(
        id: .harnessRoles,
        labelKey: .settingsHarnessRolesLabel,
        detail: Self.makeCatalogDetail(summary: summary, configStore: ctx.configStore) {
          $0.rolesRootDetail(l10n: $1)
        },
        makeController: { host in
          HarnessRolesSubpaletteController(
            context: ctx, summarySession: summary, host: host)
        }
      ),
      SettingsSubpaletteEntry(
        id: .harnessAdapters,
        labelKey: .harnessAdapterLabel,
        makeController: { host in
          HarnessAdaptersSubpaletteController(context: ctx, host: host)
        }
      ),
      SettingsSubpaletteEntry(
        id: .harnessPromptPreview,
        labelKey: .settingsHarnessPreviewLabel,
        makeController: { host in
          HarnessPromptPreviewSubpaletteController(context: ctx, host: host)
        }
      ),
    ]
  }

  private static func makeCatalogDetail(
    summary: HarnessCatalogSummarySession,
    configStore: HarnessConfigStore,
    format: @escaping (HarnessCatalogSummary, LocalizationStore) -> String?
  ) -> (LocalizationStore) -> String? {
    { l10n in
      MainActor.assumeIsolated {
        guard let loaded = summary.summary else { return nil }
        guard configStore.isAvailable else { return l10n.string(.settingsHarnessCatDbUnavailShort) }
        return format(loaded, l10n)
      }
    }
  }
}
