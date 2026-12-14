import SwiftUI

/// 設定パレット「役割」サブパレット（定義・信頼 ⇄ 割り当て＋詳細＋割り当て編集＋モデル選択）のコントローラ。
@MainActor
final class HarnessRolesSubpaletteController: SettingsSubpaletteController {
  let id: SettingsSubpaletteID = .harnessRoles

  typealias ScopeTab = HarnessRoleAssignmentRows.AssignmentScopeTab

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
    case assignmentModelPicker(
      roleName: String, scopeTab: ScopeTab, kind: HarnessAgentKind,
      returnTo: AssignmentReturnTarget)
  }

  enum PendingSelection: Equatable {
    case catalogRow(HarnessRoleRows.CatalogRowKind)
    case catalogTabAnchor(String?)
    case assignmentListRole(String?)
    case assignmentEditRow(HarnessRoleAssignmentRows.AssignmentEditRowKind)
    case modelPickerInitial
    case modelPickerFirstEnabled
    case modelPickerRow(HarnessRoleAssignmentRows.ModelPickerRowKind)
  }

  let context: HarnessSettingsContext
  let summarySession: HarnessCatalogSummarySession
  let host: SettingsSubpaletteHost

  var page: Page = .list(.catalog)
  var configSnapshot: HarnessConfigSnapshot
  var catalog: HarnessCatalog
  var catalogRows: [HarnessRoleRows.CatalogRowKind] = []
  var assignmentListRows: [HarnessRoleRows.AssignmentListRowKind] = []
  var assignmentEditRows: [HarnessRoleAssignmentRows.AssignmentEditRowKind] = []
  var modelPickerRows: [HarnessRoleAssignmentRows.ModelPickerRowKind] = []
  var overviewError: String?
  var detailError: String?
  var assignmentError: String?
  var pickerError: String?
  var pendingSelection: PendingSelection?
  var pendingClearQuery = false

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
    case .assignment(let role, let scope, _):
      return renderAssignment(roleName: role, scopeTab: scope, into: palette)
    case .assignmentModelPicker(let role, let scope, let kind, _):
      return renderModelPicker(roleName: role, scopeTab: scope, kind: kind, into: palette)
    }
  }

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
    case .assignment(let roleName, let scopeTab, let returnTo):
      activateAssignmentRow(roleName: roleName, scopeTab: scopeTab, returnTo: returnTo)
    case .assignmentModelPicker(let roleName, let scopeTab, let kind, let returnTo):
      activateModelPickerRow(
        roleName: roleName, scopeTab: scopeTab, kind: kind, returnTo: returnTo)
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
    case .absentTrust, .assignmentModelPicker: return false
    case .assignment(let roleName, let scopeTab, let returnTo):
      return rightArrowAssignmentRow(roleName: roleName, scopeTab: scopeTab, returnTo: returnTo)
    }
  }

  func handleLeft() {
    switch page {
    case .list: host.returnToRoot()
    case .detail(let id): returnToList(tab: .catalog, selectingCatalog: .role(id))
    case .absentTrust(let name): returnToList(tab: .catalog, selectingCatalog: .absentTrust(name))
    case .assignment(let role, _, let ret): leaveAssignment(roleName: role, returnTo: ret)
    case .assignmentModelPicker: break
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
      leaveAssignment(roleName: role, returnTo: ret)
    case .assignmentModelPicker(let role, let scope, _, let ret):
      leaveModelPicker(roleName: role, scopeTab: scope, returnTo: ret)
    }
    return true
  }

  func handleDelete() {
    switch page {
    case .list, .assignmentModelPicker: break
    case .detail(let identity):
      guard identity.source == .repository else { return }
      revokeTrust(name: identity.name, returnToListOnSuccess: false)
    case .absentTrust(let name): revokeTrust(name: name, returnToListOnSuccess: true)
    case .assignment(let roleName, let scopeTab, let returnTo):
      resetAssignment(roleName: roleName, scopeTab: scopeTab, returnTo: returnTo)
    }
  }

  func handleTab(forward: Bool) -> Bool {
    switch page {
    case .list(let tab):
      switchListTab(tab == .catalog ? .assignments : .catalog)
      return true
    case .assignment(let roleName, let scopeTab, let returnTo):
      switchAssignmentScope(
        roleName: roleName, nextScope: scopeTab == .global ? .workspace : .global,
        returnTo: returnTo)
      return true
    case .detail, .absentTrust, .assignmentModelPicker: return false
    }
  }

  func handleTapSegment(_ index: Int) {
    switch page {
    case .list:
      if let tab = ListTab(rawValue: index) { switchListTab(tab) }
    case .assignment(let role, _, let ret):
      if let next = ScopeTab(rawValue: index) {
        switchAssignmentScope(roleName: role, nextScope: next, returnTo: ret)
      }
    case .detail, .absentTrust, .assignmentModelPicker: break
    }
  }

  func handleQueryChange() {
    guard case .assignmentModelPicker = page else { return }
    pickerError = nil
    pendingSelection = .modelPickerFirstEnabled
    host.requestRebuild(refocus: false)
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

  func recoverFromBrokenDatabase(
    message: String, targetTab: ListTab, selection: PendingSelection
  ) {
    reloadCatalog()
    overviewError = message
    detailError = nil
    assignmentError = nil
    pickerError = nil
    pendingClearQuery = true
    page = .list(targetTab)
    pendingSelection = selection
  }

  func recoverFromBrokenDatabase(
    message: String, roleName: String, returnTo: AssignmentReturnTarget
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
