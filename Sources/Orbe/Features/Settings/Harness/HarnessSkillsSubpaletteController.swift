import SwiftUI

/// 設定パレット「スキル」サブパレット（一覧 → 詳細の 2 段ドリル）のコントローラ。
@MainActor
final class HarnessSkillsSubpaletteController: SettingsSubpaletteController {
  let id: SettingsSubpaletteID = .harnessSkills

  enum Page: Equatable {
    case list
    case detail(HarnessSkillIdentity)
    case absentTrust(String)
  }

  private let context: HarnessSettingsContext
  private let summarySession: HarnessCatalogSummarySession
  private let host: SettingsSubpaletteHost

  private(set) var page: Page = .list
  private(set) var configSnapshot: HarnessConfigSnapshot
  private(set) var catalog: HarnessCatalog
  private(set) var listRows: [HarnessSkillRows.RowKind] = []
  private(set) var overviewError: String?
  private(set) var detailError: String?
  private var pendingSelectRow: HarnessSkillRows.RowKind?

  init(
    context: HarnessSettingsContext,
    summarySession: HarnessCatalogSummarySession,
    host: SettingsSubpaletteHost
  ) {
    self.context = context
    self.summarySession = summarySession
    self.host = host
    let config = context.configStore.snapshot()
    self.configSnapshot = config
    self.catalog = context.loadFullCatalog(config: config)
    summarySession.update(from: self.catalog.full)
  }

  func render(into palette: PaletteModel) -> Int? {
    palette.fieldVisible = false
    palette.fieldIsFilter = false
    palette.placeholder = ""
    palette.segments = []
    palette.caption = ""
    palette.headerPills = [context.targetHeaderPill(l10n: host.localization)]

    switch page {
    case .list:
      return renderList(into: palette)
    case .detail(let identity):
      guard let entry = skillEntry(for: identity) else {
        page = .list
        return renderList(into: palette)
      }
      renderDetail(entry: entry, into: palette)
      return nil
    case .absentTrust(let name):
      guard catalog.full.isConfigAvailable, let digest = trustedDigest(for: name) else {
        page = .list
        return renderList(into: palette)
      }
      renderAbsentTrust(name: name, recordedDigest: digest, into: palette)
      return nil
    }
  }

  func handleActivate() {
    switch page {
    case .list:
      _ = openSelectedRow()
    case .detail(let identity):
      guard let entry = skillEntry(for: identity) else { return }
      if catalog.full.isConfigAvailable && entry.canTrust {
        trustSkill(entry)
      } else if canInsertSkill(entry) {
        insertSkill(entry)
      }
    case .absentTrust:
      break
    }
  }

  func handleRight() -> Bool {
    guard case .list = page else { return false }
    return openSelectedRow()
  }

  func handleLeft() {
    switch page {
    case .list:
      host.returnToRoot()
    case .detail(let identity):
      returnToList(selecting: .skill(identity))
    case .absentTrust(let name):
      returnToList(selecting: .absentTrust(name))
    }
  }

  func handleEscape() -> Bool {
    switch page {
    case .list:
      return false
    case .detail(let identity):
      returnToList(selecting: .skill(identity))
      return true
    case .absentTrust(let name):
      returnToList(selecting: .absentTrust(name))
      return true
    }
  }

  func handleDelete() {
    switch page {
    case .list:
      break
    case .detail(let identity):
      guard identity.source == .repository else { return }
      revokeTrust(name: identity.name, returnToListOnSuccess: false)
    case .absentTrust(let name):
      revokeTrust(name: name, returnToListOnSuccess: true)
    }
  }

  private func renderList(into palette: PaletteModel) -> Int? {
    let l10n = host.localization
    palette.breadcrumb = l10n.string(.settingsHarnessSkillBreadcrumb)
    palette.customBody = nil
    palette.customBodyFocusesCard = false
    palette.hint = l10n.string(.settingsHarnessSkillListHint)

    let built = HarnessSkillRows.buildList(
      full: catalog.full, configSnapshot: configSnapshot, context: context,
      overviewError: overviewError, l10n: l10n)
    listRows = built.kinds
    palette.rows = built.items

    if let target = pendingSelectRow {
      pendingSelectRow = nil
      return listRows.firstIndex(of: target)
    }
    return nil
  }

  private func renderDetail(entry: HarnessSkillCatalogEntry, into palette: PaletteModel) {
    let l10n = host.localization
    let safeName = HarnessCatalogPresentation.safeDisplayName(entry.name)
    let recorded = entry.source == .repository ? trustedDigest(for: entry.name) : nil
    let detailModel = HarnessSkillDetailModel(
      entry: entry, trustedDigest: recorded,
      isConfigAvailable: catalog.full.isConfigAvailable,
      canInsertIntoComposer: context.canInsertIntoComposer(),
      errorMessage: detailError)

    palette.breadcrumb = l10n.format(.settingsHarnessSkillDetailCrumb, safeName)
    palette.rows = []
    palette.customBodyFocusesCard = true
    palette.customBody = AnyView(
      HarnessSkillDetailView(
        model: detailModel,
        onTrust: { [weak self] in self?.trustSkill(entry) },
        onInsert: { [weak self] in self?.insertSkill(entry) },
        onRevoke: { [weak self] in
          self?.revokeTrust(name: entry.name, returnToListOnSuccess: false)
        },
        onCopyRawBody: { [context] raw in context.copyToClipboard(raw) }))
    palette.hint = detailHint(
      canTrust: detailModel.canTrust,
      canInsert: detailModel.canInsert,
      canRevoke: detailModel.canRevoke)
  }

  private func renderAbsentTrust(
    name: String, recordedDigest: String, into palette: PaletteModel
  ) {
    let l10n = host.localization
    let safeName = HarnessCatalogPresentation.safeDisplayName(name)
    palette.breadcrumb = l10n.format(.settingsHarnessSkillDetailCrumb, safeName)
    palette.rows = []
    palette.customBodyFocusesCard = true
    palette.customBody = AnyView(
      HarnessAbsentTrustDetailView(
        displayName: "/\(safeName)",
        note: l10n.string(.settingsHarnessSkillAbsentNote),
        recordedDigest: recordedDigest,
        errorMessage: detailError,
        onRevoke: { [weak self] in
          self?.revokeTrust(name: name, returnToListOnSuccess: true)
        }))
    palette.hint = l10n.string(.settingsHarnessCatRevokeOnlyHint)
  }

  private func detailHint(canTrust: Bool, canInsert: Bool, canRevoke: Bool) -> String {
    let key: L10nKey =
      switch (canTrust, canInsert, canRevoke) {
      case (true, _, true): .settingsHarnessSharedDetailHintBoth
      case (true, _, false): .settingsHarnessSharedDetailHintTrustOnly
      case (false, true, true): .settingsHarnessSkillHintInsertRev
      case (false, true, false): .settingsHarnessSkillHintInsert
      case (false, false, true): .settingsHarnessCatRevokeOnlyHint
      case (false, false, false): .settingsHarnessSharedDetailHintBackOnly
      }
    return host.localization.string(key)
  }

  private func openSelectedRow() -> Bool {
    guard let row = selectedListRow else { return false }
    switch row {
    case .skill(let identity):
      overviewError = nil
      detailError = nil
      page = .detail(identity)
      host.requestRebuild(refocus: true)
      return true
    case .absentTrust(let name):
      overviewError = nil
      detailError = nil
      page = .absentTrust(name)
      host.requestRebuild(refocus: true)
      return true
    case .banner, .sectionHeader, .empty:
      return false
    }
  }

  private func trustSkill(_ entry: HarnessSkillCatalogEntry) {
    guard catalog.full.isConfigAvailable, entry.canTrust,
      let scope = catalog.full.repositoryTarget?.scope,
      let digest = entry.digestSHA256
    else { return }
    detailError = nil
    do {
      try context.configStore.setTrust(
        scope: scope, kind: .skill, name: entry.name, digestSHA256: digest)
      reloadCatalog()
    } catch {
      handleDetailWriteFailure(error, fallbackRow: .skill(entry.identity))
    }
    host.requestRebuild(refocus: true)
  }

  private func revokeTrust(name: String, returnToListOnSuccess: Bool) {
    guard catalog.full.isConfigAvailable,
      let scope = catalog.full.repositoryTarget?.scope,
      trustedDigest(for: name) != nil
    else { return }
    detailError = nil
    do {
      try context.configStore.revokeTrust(scope: scope, kind: .skill, name: name)
      reloadCatalog()
      if returnToListOnSuccess {
        page = .list
      }
    } catch {
      let fallback: HarnessSkillRows.RowKind =
        returnToListOnSuccess
        ? .absentTrust(name)
        : .skill(HarnessSkillIdentity(name: name, source: .repository))
      handleDetailWriteFailure(error, fallbackRow: fallback)
    }
    host.requestRebuild(refocus: true)
  }

  private func insertSkill(_ entry: HarnessSkillCatalogEntry) {
    guard canInsertSkill(entry) else { return }
    if context.insertIntoComposer("/\(entry.name) ") {
      host.dismissPalette()
    } else {
      host.requestRebuild(refocus: true)
    }
  }

  private func canInsertSkill(_ entry: HarnessSkillCatalogEntry) -> Bool {
    if !catalog.full.isConfigAvailable && entry.source == .repository {
      return false
    }
    return entry.isActive && context.canInsertIntoComposer()
  }

  private func handleDetailWriteFailure(_ error: Error, fallbackRow: HarnessSkillRows.RowKind) {
    let message = HarnessSettingsContext.sanitizedStoreError(error, l10n: host.localization)
    if !context.configStore.isAvailable {
      reloadCatalog()
      overviewError = message
      detailError = nil
      page = .list
      pendingSelectRow = fallbackRow
    } else {
      detailError = message
    }
  }

  private func returnToList(selecting row: HarnessSkillRows.RowKind) {
    detailError = nil
    page = .list
    pendingSelectRow = row
    host.requestRebuild(refocus: true)
  }

  private func reloadCatalog() {
    let config = context.configStore.snapshot()
    configSnapshot = config
    catalog = context.loadFullCatalog(config: config)
    summarySession.update(from: catalog.full)
  }

  private var selectedListRow: HarnessSkillRows.RowKind? {
    let index = host.selectedIndex
    guard listRows.indices.contains(index) else { return nil }
    return listRows[index]
  }

  private func skillEntry(for identity: HarnessSkillIdentity) -> HarnessSkillCatalogEntry? {
    catalog.full.skills.first { $0.identity == identity }
  }

  private func trustedDigest(for name: String) -> String? {
    guard let scope = catalog.full.repositoryTarget?.scope else { return nil }
    return configSnapshot.trustedDigest(scope: scope, kind: .skill, name: name)
  }
}
