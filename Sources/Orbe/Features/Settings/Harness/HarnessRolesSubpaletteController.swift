import SwiftUI

/// 設定パレット「役割」サブパレット（定義・信頼 ⇄ 割り当て＋詳細＋役割の優先順の編集）のコントローラ。
@MainActor
final class HarnessRolesSubpaletteController: SettingsSubpaletteController {
  let id: SettingsSubpaletteID = .harnessRoles

  /// 役割の優先順の保存先（面のセグメント）。
  enum ScopeTab: Int, CaseIterable {
    case global
    case workspace

    var settingsScope: SettingsScope { self == .global ? .global : .workspace }
  }

  enum ListTab: Int, CaseIterable { case catalog, assignments }

  enum AssignmentReturnTarget: Equatable {
    case list
    case detail(HarnessRoleIdentity)
  }

  enum Page: Equatable {
    case list(ListTab)
    case detail(HarnessRoleIdentity)
    case absentTrust(String)
    case assignment(roleName: String, scopeTab: ScopeTab, returnTo: AssignmentReturnTarget)
  }

  enum PendingSelection: Equatable {
    case catalogRow(HarnessRoleRows.CatalogRowKind)
    case catalogTabAnchor(String?)
    case assignmentListRole(String?)
    case assignmentInitial
  }

  let context: HarnessSettingsContext
  let summarySession: HarnessCatalogSummarySession
  let host: SettingsSubpaletteHost

  var page: Page = .list(.catalog)
  var configSnapshot: HarnessConfigSnapshot
  var catalog: HarnessCatalog
  var catalogRows: [HarnessRoleRows.CatalogRowKind] = []
  var assignmentListRows: [HarnessRoleRows.AssignmentListRowKind] = []
  /// 優先順の編集面の行（見出し・失敗理由は nil）。
  var assignmentRows: [HarnessFallbackPriorityRows.RowKind?] = []
  /// 優先順の編集面を開いている間だけある編集器。
  var assignmentEditor: HarnessFallbackChainEditor?
  var overviewError: String?
  var detailError: String?
  var pendingSelection: PendingSelection?
  var pendingClearQuery = false
  private var configObserver: UUID?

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
    // 優先順・温存の変更はファイルを読み直さず、設定 DB のスナップショットだけを取り直して描き直す。外部契機で
    // 設定 DB が壊れたときは、優先順の編集面を閉じて一覧面へ戻す。
    configObserver = context.configStore.addChangeObserver { [weak self] kind in
      guard let self else { return }
      switch kind {
      case .fallbackPriorities, .reservedPools:
        self.configSnapshot = self.context.configStore.snapshot()
        self.host.requestRebuild(refocus: false)
      case .databaseFault:
        guard case .assignment(let roleName, _, let returnTo) = self.page else { return }
        self.recoverFromBrokenDatabase(message: nil, roleName: roleName, returnTo: returnTo)
        self.host.requestRebuild(refocus: true)
      case .manualSelection, .trust:
        break
      }
    }
  }

  func render(into palette: PaletteModel) -> Int? {
    if pendingClearQuery {
      pendingClearQuery = false
      palette.query = ""
    }
    switch page {
    case .list(let tab): return renderList(tab: tab, into: palette)
    case .detail(let id):
      guard let entry = roleEntry(for: id) else { return fallbackToCatalogList(into: palette) }
      renderDetail(entry: entry, into: palette)
      return nil
    case .absentTrust(let name):
      guard catalog.full.isConfigAvailable, let digest = trustedDigest(for: name) else {
        return fallbackToCatalogList(into: palette)
      }
      renderAbsentTrust(name: name, recordedDigest: digest, into: palette)
      return nil
    case .assignment(let role, let scope, let returnTo):
      guard context.configStore.isAvailable else {
        recoverFromBrokenDatabase(message: nil, roleName: role, returnTo: returnTo)
        return render(into: palette)
      }
      return renderAssignment(roleName: role, scopeTab: scope, into: palette)
    }
  }

  func willLeave() {
    if let configObserver {
      context.configStore.removeChangeObserver(configObserver)
      self.configObserver = nil
    }
    assignmentEditor?.stop()
    assignmentEditor = nil
  }

  /// 優先順の編集面でピッカーを開いているか。
  var isAssignmentPickerOpen: Bool { assignmentEditor?.pickerMode != nil }

  private func fallbackToCatalogList(into palette: PaletteModel) -> Int? {
    page = .list(.catalog)
    return renderList(tab: .catalog, into: palette)
  }

  func handleActivate() {
    switch page {
    case .list(let tab):
      _ = openSelectedListRow(tab: tab)
    case .detail(let identity):
      guard let entry = roleEntry(for: identity) else { return }
      if catalog.full.isConfigAvailable && entry.canTrust {
        trustRole(entry)
      } else if canEditAssignment(for: entry) {
        openAssignment(roleName: entry.name, returnTo: .detail(identity))
      }
    case .absentTrust:
      break
    case .assignment:
      activateAssignmentRow()
    }
  }

  func handleRight() -> Bool {
    switch page {
    case .list(let tab): return openSelectedListRow(tab: tab)
    case .detail(let identity):
      guard let entry = roleEntry(for: identity), canEditAssignment(for: entry) else {
        return false
      }
      openAssignment(roleName: entry.name, returnTo: .detail(identity))
      return true
    case .absentTrust: return false
    case .assignment: return rightArrowAssignmentRow()
    }
  }

  func handleLeft() {
    switch page {
    case .list: host.returnToRoot()
    case .detail(let id): returnToList(tab: .catalog, selectingCatalog: .role(id))
    case .absentTrust(let name): returnToList(tab: .catalog, selectingCatalog: .absentTrust(name))
    case .assignment(let role, _, let ret):
      guard !isAssignmentPickerOpen else { return }
      leaveAssignment(roleName: role, returnTo: ret)
    }
  }

  func handleEscape() -> Bool {
    switch page {
    case .list: return false
    case .detail(let id):
      returnToList(tab: .catalog, selectingCatalog: .role(id))
    case .absentTrust(let name):
      returnToList(tab: .catalog, selectingCatalog: .absentTrust(name))
    case .assignment(let role, _, let ret):
      if isAssignmentPickerOpen {
        assignmentEditor?.closePicker()
      } else {
        leaveAssignment(roleName: role, returnTo: ret)
      }
    }
    return true
  }

  func handleDelete() {
    switch page {
    case .list: break
    case .detail(let identity):
      guard identity.source == .repository else { return }
      revokeTrust(name: identity.name, returnToListOnSuccess: false)
    case .absentTrust(let name): revokeTrust(name: name, returnToListOnSuccess: true)
    case .assignment:
      guard !isAssignmentPickerOpen, let row = selectedAssignmentRow else { return }
      assignmentEditor?.delete(row)
    }
  }

  func handleTab(forward: Bool) -> Bool {
    switch page {
    case .list(let tab):
      switchListTab(tab == .catalog ? .assignments : .catalog)
      return true
    case .assignment(let roleName, let scopeTab, let returnTo):
      guard !isAssignmentPickerOpen else { return false }
      switchAssignmentScope(
        roleName: roleName, nextScope: scopeTab == .global ? .workspace : .global,
        returnTo: returnTo)
      return true
    case .detail, .absentTrust: return false
    }
  }

  func handleOptionUp() -> Bool { moveSelectedAssignmentRow(up: true) }
  func handleOptionDown() -> Bool { moveSelectedAssignmentRow(up: false) }

  func handleTapSegment(_ index: Int) {
    switch page {
    case .list:
      if let tab = ListTab(rawValue: index) { switchListTab(tab) }
    case .assignment(let role, _, let ret):
      if !isAssignmentPickerOpen, let next = ScopeTab(rawValue: index) {
        switchAssignmentScope(roleName: role, nextScope: next, returnTo: ret)
      }
    case .detail, .absentTrust: break
    }
  }

  func handleQueryChange() {
    guard case .assignment = page, isAssignmentPickerOpen else { return }
    assignmentEditor?.pickerQueryChanged()
  }

  func reloadCatalog() {
    let config = context.configStore.snapshot()
    configSnapshot = config
    catalog = context.loadFullCatalog(config: config)
    summarySession.update(from: catalog.full)
  }

  func roleEntry(for identity: HarnessRoleIdentity) -> HarnessRoleCatalogEntry? {
    catalog.full.roles.first { $0.identity == identity }
  }

  func trustedDigest(for name: String) -> String? {
    guard let scope = catalog.full.repositoryTarget?.scope else { return nil }
    return configSnapshot.trustedDigest(scope: scope, kind: .role, name: name)
  }

  func canEditAssignment(for entry: HarnessRoleCatalogEntry) -> Bool {
    catalog.full.isConfigAvailable && HarnessCatalogIdentifier.isValidRoleName(entry.name)
  }

  /// `message` は書き込みの失敗理由（外部契機の故障では `nil`。一覧面の DB 利用不可の行が示す）。
  func recoverFromBrokenDatabase(
    message: String?, targetTab: ListTab, selection: PendingSelection
  ) {
    reloadCatalog()
    overviewError = message
    detailError = nil
    assignmentEditor?.stop()
    assignmentEditor = nil
    pendingClearQuery = true
    page = .list(targetTab)
    pendingSelection = selection
  }

  func recoverFromBrokenDatabase(
    message: String?, roleName: String, returnTo: AssignmentReturnTarget
  ) {
    switch returnTo {
    case .list:
      recoverFromBrokenDatabase(
        message: message, targetTab: .assignments, selection: .assignmentListRole(roleName))
    case .detail(let identity):
      recoverFromBrokenDatabase(
        message: message, targetTab: .catalog, selection: .catalogRow(.role(identity)))
    }
  }
}
