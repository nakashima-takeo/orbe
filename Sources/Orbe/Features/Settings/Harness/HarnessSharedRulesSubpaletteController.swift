import SwiftUI

/// 「チーム共有ルール」サブパレット（一覧面＋SHA-256 信頼確認詳細面）のコントローラ。
@MainActor
final class HarnessSharedRulesSubpaletteController: SettingsSubpaletteController {
  let id: SettingsSubpaletteID = .harnessSharedRules

  enum ScopeTab: Int, CaseIterable {
    case global
    case repository
  }

  enum Page: Equatable {
    case overview
    case fileDetail(HarnessSharedInstructionFile)
  }

  private let context: HarnessSettingsContext
  private let host: SettingsSubpaletteHost
  private weak var renderedPalette: PaletteModel?

  private(set) var scopeTab: ScopeTab = .global
  private(set) var page: Page = .overview
  private(set) var snapshot: HarnessSharedInstructionsSnapshot
  private(set) var overviewRows: [HarnessSharedRuleRows.RowKind] = []
  private(set) var overviewError: String?
  private(set) var detailError: String?
  private var pendingSelectRow: HarnessSharedRuleRows.RowKind?

  init(context: HarnessSettingsContext, host: SettingsSubpaletteHost) {
    self.context = context
    self.host = host
    self.snapshot = HarnessSharedInstructionLoader.loadAll(
      target: context.repositoryTarget, config: context.configStore.snapshot())
  }

  func render(into palette: PaletteModel) -> Int? {
    renderedPalette = palette
    palette.fieldVisible = false
    palette.fieldIsFilter = false
    palette.placeholder = ""
    palette.headerPills = [context.targetHeaderPill(l10n: host.localization)]

    switch page {
    case .overview:
      return renderOverview(into: palette)
    case .fileDetail(let file):
      renderDetail(file: file, into: palette)
      return nil
    }
  }

  func handleActivate() {
    switch page {
    case .overview:
      activateOverviewRow()
    case .fileDetail(let file):
      guard let entry = entry(for: file), entry.canTrust else { return }
      trustFile(file, entry: entry)
    }
  }

  func handleRight() -> Bool {
    guard case .overview = page else { return false }
    activateOverviewRow()
    return true
  }

  func handleLeft() {
    switch page {
    case .overview:
      host.returnToRoot()
    case .fileDetail(let file):
      returnToOverview(selecting: file)
    }
  }

  func handleEscape() -> Bool {
    switch page {
    case .overview:
      return false
    case .fileDetail(let file):
      returnToOverview(selecting: file)
      return true
    }
  }

  func handleDelete() {
    switch page {
    case .overview:
      resetSelectedRepositoryOverride()
    case .fileDetail(let file):
      revokeTrust(for: file)
    }
  }

  func handleTab(forward: Bool) -> Bool {
    guard case .overview = page else { return false }
    let next: ScopeTab = scopeTab == .global ? .repository : .global
    switchScopeTab(next)
    return true
  }

  func handleTapSegment(_ index: Int) {
    guard case .overview = page, let tab = ScopeTab(rawValue: index) else { return }
    switchScopeTab(tab)
  }

  private func renderOverview(into palette: PaletteModel) -> Int? {
    let l10n = host.localization
    palette.breadcrumb = l10n.string(.settingsHarnessSharedRulesBreadcrumb)
    palette.segments = HarnessSharedRuleRows.buildScopeSegments(
      snapshot: snapshot, scopeTab: scopeTab, context: context, l10n: l10n)
    palette.caption = l10n.string(.settingsHarnessSharedCaption)
    palette.customBody = nil
    palette.customBodyFocusesCard = false
    palette.hint = l10n.string(
      scopeTab == .global ? .settingsHarnessSharedHintGlobal : .settingsHarnessSharedHintRepository)

    let built = HarnessSharedRuleRows.buildOverview(
      snapshot: snapshot, scopeTab: scopeTab, overviewError: overviewError,
      context: context, l10n: l10n)
    overviewRows = built.kinds
    palette.rows = built.items

    if let targetRow = pendingSelectRow {
      pendingSelectRow = nil
      return overviewRows.firstIndex(of: targetRow)
    }
    return nil
  }

  private func renderDetail(file: HarnessSharedInstructionFile, into palette: PaletteModel) {
    let l10n = host.localization
    let entry = self.entry(for: file) ?? fallbackEntry(for: file)
    let trustedDigest = snapshot.repositoryTarget.flatMap {
      context.configStore.trustedDigest(
        scope: $0.scope, kind: .instructionFile, name: file.rawValue)
    }
    palette.breadcrumb = l10n.format(.settingsHarnessSharedDetailBreadcrumb, file.rawValue)
    palette.segments = []
    palette.caption = ""
    palette.rows = []
    palette.customBodyFocusesCard = true
    let detailModel = HarnessSharedRuleDetailModel(
      entry: entry, trustedDigest: trustedDigest, errorMessage: detailError)
    palette.customBody = AnyView(
      HarnessSharedRuleDetailView(
        model: detailModel,
        onTrust: { [weak self] in
          guard let self, let current = self.entry(for: file), current.canTrust else { return }
          self.trustFile(file, entry: current)
        },
        onRevoke: { [weak self] in
          self?.revokeTrust(for: file)
        }
      ))
    palette.hint = detailHint(canTrust: detailModel.canTrust, canRevoke: detailModel.canRevoke)
  }

  private func detailHint(canTrust: Bool, canRevoke: Bool) -> String {
    let key: L10nKey =
      switch (canTrust, canRevoke) {
      case (true, true): .settingsHarnessSharedDetailHintBoth
      case (true, false): .settingsHarnessSharedDetailHintTrustOnly
      case (false, true): .settingsHarnessSharedDetailHintRevoke
      case (false, false): .settingsHarnessSharedDetailHintBackOnly
      }
    return host.localization.string(key)
  }

  private func switchScopeTab(_ next: ScopeTab) {
    guard next != scopeTab else { return }
    overviewError = nil
    scopeTab = next
    pendingSelectRow = selectedOverviewRow
    host.requestRebuild()
  }

  private func activateOverviewRow() {
    guard let row = selectedOverviewRow else { return }
    switch row {
    case .fileStatus(let file):
      guard let index = renderedPalette?.selected,
        renderedPalette?.rows.indices.contains(index) == true,
        renderedPalette?.rows[index].enabled == true
      else { return }
      overviewError = nil
      detailError = nil
      page = .fileDetail(file)
      host.requestRebuild(refocus: true)
    case .cliPolicy(let file, let agent):
      togglePolicy(file: file, agent: agent)
    case .errorBanner, .configUnavailable, .repositoryUnresolved, .fileSection:
      break
    }
  }

  private func togglePolicy(file: HarnessSharedInstructionFile, agent: HarnessAgentKind) {
    guard snapshot.isConfigAvailable else { return }
    overviewError = nil
    let scope: HarnessSharedPolicyScope
    let current: HarnessSharedInstructionMode
    switch scopeTab {
    case .global:
      scope = .global
      current =
        context.configStore.sharedInstructionPolicy(file: file, agent: agent, scope: .global)
        ?? .cliNative
    case .repository:
      guard let repoScope = snapshot.repositoryTarget?.scope else { return }
      scope = .repository(repoScope)
      current = entry(for: file)?.policies[agent]?.mode ?? .cliNative
    }
    let next: HarnessSharedInstructionMode = current == .cliNative ? .orbeAppend : .cliNative
    do {
      try context.configStore.setSharedInstructionPolicy(
        next, file: file, agent: agent, scope: scope)
      reloadSnapshot()
    } catch {
      overviewError = HarnessSettingsContext.sanitizedStoreError(error, l10n: host.localization)
    }
    pendingSelectRow = .cliPolicy(file: file, agent: agent)
    host.requestRebuild()
  }

  private func resetSelectedRepositoryOverride() {
    guard scopeTab == .repository,
      snapshot.isConfigAvailable,
      let repoScope = snapshot.repositoryTarget?.scope,
      case .cliPolicy(let file, let agent) = selectedOverviewRow,
      entry(for: file)?.policies[agent]?.repositoryOverride != nil
    else { return }
    overviewError = nil
    do {
      try context.configStore.removeSharedInstructionPolicy(
        file: file, agent: agent, scope: .repository(repoScope))
      reloadSnapshot()
    } catch {
      overviewError = HarnessSettingsContext.sanitizedStoreError(error, l10n: host.localization)
    }
    pendingSelectRow = .cliPolicy(file: file, agent: agent)
    host.requestRebuild()
  }

  private func trustFile(
    _ file: HarnessSharedInstructionFile, entry: HarnessSharedInstructionEntry
  ) {
    guard let scope = snapshot.repositoryTarget?.scope,
      let digest = entry.digestSHA256
    else { return }
    detailError = nil
    do {
      try context.configStore.setTrust(
        scope: scope, kind: .instructionFile, name: file.rawValue, digestSHA256: digest)
      reloadSnapshot()
    } catch {
      detailError = HarnessSettingsContext.sanitizedStoreError(error, l10n: host.localization)
    }
    host.requestRebuild(refocus: true)
  }

  private func revokeTrust(for file: HarnessSharedInstructionFile) {
    guard let scope = snapshot.repositoryTarget?.scope,
      context.configStore.trustedDigest(
        scope: scope, kind: .instructionFile, name: file.rawValue) != nil
    else { return }
    detailError = nil
    do {
      try context.configStore.revokeTrust(
        scope: scope, kind: .instructionFile, name: file.rawValue)
      reloadSnapshot()
    } catch {
      detailError = HarnessSettingsContext.sanitizedStoreError(error, l10n: host.localization)
    }
    host.requestRebuild(refocus: true)
  }

  private func returnToOverview(selecting file: HarnessSharedInstructionFile) {
    detailError = nil
    page = .overview
    pendingSelectRow = .fileStatus(file)
    host.requestRebuild(refocus: true)
  }

  private func reloadSnapshot() {
    snapshot = HarnessSharedInstructionLoader.loadAll(
      target: context.repositoryTarget, config: context.configStore.snapshot())
  }

  private var selectedOverviewRow: HarnessSharedRuleRows.RowKind? {
    guard let index = renderedPalette?.selected, overviewRows.indices.contains(index) else {
      return nil
    }
    return overviewRows[index]
  }

  private func entry(for file: HarnessSharedInstructionFile) -> HarnessSharedInstructionEntry? {
    snapshot.entries.first { $0.file == file }
  }

  private func fallbackEntry(for file: HarnessSharedInstructionFile)
    -> HarnessSharedInstructionEntry
  {
    HarnessSharedInstructionEntry(
      file: file, filePath: nil, policies: [:], status: .repositoryUnresolved, canTrust: false)
  }
}
