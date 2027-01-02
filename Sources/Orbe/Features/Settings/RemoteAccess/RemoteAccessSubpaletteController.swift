import SwiftUI

struct RemoteAccessSettings {
  let access: RemoteAccess
  let installer: RelayInstaller?
  let pushKeys: PushKeyStore
  let teamId: String?
  let chooseKeyFile: @MainActor () -> URL?

  // 鍵を作れるのは、アプリの識別子を登録したチームだけ。チームを持たない版では、通知に触れない。
  var canPush: Bool { teamId != nil }

  @MainActor var hasNewRelayProgram: Bool {
    guard let relay = access.relay, access.isRelayMissing != true else { return false }
    return installer?.hasNewProgram(for: relay) == true
  }
}

@MainActor
final class RemoteAccessSubpaletteController: SettingsSubpaletteController {
  enum Page: Equatable {
    case list
    case choice
    case registration(by: RemoteRoute, isChange: Bool)
    case change
    case relay
    case pushKey
    case device(Data)
  }

  private enum Selection {
    case automatic
    case row(RemoteAccessRows.Kind)
  }

  let id: SettingsSubpaletteID = .remoteAccess

  let settings: RemoteAccessSettings
  let host: SettingsSubpaletteHost
  var page: Page = .list
  private var rows: [RemoteAccessRows.Kind] = []
  private var pendingSelection: Selection?
  var notice = ""
  var errorMessage: String?
  var isCopied = false
  var placement: RelayInstaller.Placement?
  var hasChangedRoute = false
  var cancelOverdue: () -> Void = {}
  private var listener: UUID?

  init(settings: RemoteAccessSettings, host: SettingsSubpaletteHost) {
    self.settings = settings
    self.host = host
    let access = settings.access
    pendingSelection = .row(access.devices.isEmpty ? .register : .acceptance)
    settleRelayJob()
    listener = access.addListener { [weak self] in
      self?.leaveMissingPage()
      self?.settleRelayJob()
      self?.rebuildKeepingSelection()
    }
  }

  nonisolated static func entry(for settings: RemoteAccessSettings) -> SettingsSubpaletteEntry {
    SettingsSubpaletteEntry(
      id: .remoteAccess, labelKey: .settingsRemoteAccessLabel,
      searchKeywordKeys: [
        .settingsRemoteAccessNote, .settingsRoute, .settingsRouteTailscale, .settingsRouteRelay,
        .settingsRelay,
      ] + (settings.canPush ? [.settingsPushKey] : []),
      detail: { $0.string(.settingsRemoteAccessNote) },
      makeController: { RemoteAccessSubpaletteController(settings: settings, host: $0) })
  }

  var access: RemoteAccess { settings.access }
  var installer: RelayInstaller? { settings.installer }
  var job: RelayInstaller.State { installer?.state ?? .idle }
  var l10n: LocalizationStore { host.localization }

  private var shownDevice: RegisteredDevice? {
    guard case .device(let key) = page else { return nil }
    return access.devices.first { $0.deviceKey == key }
  }

  private var rowAfterUnregistering: RemoteAccessRows.Kind {
    access.devices.first.map { .device($0.deviceKey) } ?? .register
  }

  private var selectedRow: RemoteAccessRows.Kind? {
    rows.indices.contains(host.selectedIndex) ? rows[host.selectedIndex] : nil
  }

  func render(into palette: PaletteModel) -> Int? {
    leaveMissingPage()
    palette.query = ""
    palette.fieldVisible = false
    palette.fieldIsFilter = false
    palette.placeholder = ""
    palette.headerPills = []
    palette.segments = []
    palette.customBody = nil
    let built = renderPage(into: palette)
    rows = built.map(\.kind)
    palette.rows = built.map(\.item)
    let isActionable = palette.rows.contains(where: \.enabled)
    palette.customBodyFocusesCard = !isActionable
    if !isActionable { palette.hint = l10n.string(.settingsHarnessPluginDetailHintBack) }
    guard let pending = pendingSelection else { return nil }
    pendingSelection = nil
    let index = { (row: RemoteAccessRows.Kind) in
      self.rows.firstIndex(of: row).flatMap { palette.rows[$0].enabled ? $0 : nil }
    }
    if case .row(let row) = pending, let found = index(row) { return found }
    // 選んでいた行が一覧から消えても、受け付けの切り替えを選ばない。
    let substitute = page == .list ? index(.register) ?? index(.route) : nil
    return substitute ?? palette.automaticSelection
  }

  private func leaveMissingPage() {
    if case .device(let key) = page, shownDevice == nil {
      page = .list
      pendingSelection = .row(.device(key))
    }
    if case .row(.device(let key))? = pendingSelection,
      !access.devices.contains(where: { $0.deviceKey == key })
    {
      pendingSelection = .row(rowAfterUnregistering)
    }
    if page == .relay, access.relay == nil, !job.isRunning {
      page = .list
      pendingSelection = .row(.relay)
    }
  }

  private func renderPage(into palette: PaletteModel) -> [RemoteAccessRows.Row] {
    palette.caption = ""
    palette.hint = l10n.string(.settingsRemoteAccessActionHint)
    switch page {
    case .list:
      palette.breadcrumb = l10n.string(.settingsRemoteAccessBreadcrumb)
      palette.caption = notice
      palette.hint = l10n.string(.settingsRemoteAccessListHint)
      return RemoteAccessRows.list(
        .init(settings: settings, errorMessage: errorMessage), l10n: l10n)
    case .choice:
      palette.breadcrumb = l10n.string(.settingsRemoteAccessRegisterBreadcrumb)
      palette.hint = l10n.string(.settingsSubHintOpen)
      return RemoteAccessRows.choicePage(
        in: access, failure: job.setupFailure, l10n: l10n)
    case .registration(let route, _):
      palette.breadcrumb = l10n.string(.settingsRemoteAccessRegisterBreadcrumb)
      return renderRegistration(by: route, into: palette)
    case .change:
      palette.breadcrumb = l10n.string(.settingsRouteBreadcrumb)
      return RemoteAccessRows.changePage(
        to: otherRoute, in: access, errorMessage: errorMessage, l10n: l10n)
    case .relay:
      palette.breadcrumb = l10n.string(.settingsRelayBreadcrumb)
      return renderRelay(into: palette)
    case .pushKey:
      palette.breadcrumb = l10n.string(.settingsPushKeyBreadcrumb)
      palette.caption = l10n.string(.settingsPushKeyNote)
      return RemoteAccessRows.pushKeyPage(settings, errorMessage: errorMessage, l10n: l10n)
    case .device:
      guard let device = shownDevice else { return [] }
      palette.breadcrumb = l10n.format(.settingsRemoteAccessDeviceBreadcrumb, device.name)
      palette.caption = RemoteAccessRows.deviceNote(device, now: access.date(), l10n: l10n)
      return RemoteAccessRows.device(
        device, showsPush: settings.canPush, now: access.date(), l10n: l10n)
    }
  }

  private func renderRegistration(
    by route: RemoteRoute, into palette: PaletteModel
  ) -> [RemoteAccessRows.Row] {
    let isOverdue = watchOverdue()
    let state = RemoteRegistrationState(
      access, job: route == .relay ? job : .idle,
      connecting: .connecting(
        takesMinutes: placement?.isSubdomainNew == true, isOverdue: isOverdue),
      isNewRelay: placement != nil && !isOverdue, l10n: l10n)
    if state.hasBody {
      palette.customBody = AnyView(
        RemoteRegistrationView(state: state, clock: access.clock, hasOwnScanNote: asksToRescan))
    }
    return RemoteAccessRows.registration(
      .init(
        state: state, isCopied: isCopied, banner: banner, access: access,
        needsManualRevocation: needsManualRevocation), l10n: l10n)
  }

  private func renderRelay(into palette: PaletteModel) -> [RemoteAccessRows.Row] {
    if let relay = access.relay, !job.isRunning {
      let news = settings.hasNewRelayProgram ? l10n.string(.settingsRelayNewProgram) : ""
      palette.caption = [
        notice, relay.account.name, relay.url.absoluteString, news,
        l10n.string(.settingsRelayNeedsPermission),
      ].filter { !$0.isEmpty }.joined(separator: "\n")
    }
    return RemoteAccessRows.relayPage(
      .init(access: access, job: job, needsManualRevocation: needsManualRevocation), l10n: l10n)
  }

  func handleActivate() {
    guard host.isRowEnabled(at: host.selectedIndex), let row = selectedRow else { return }
    switch row {
    case .acceptance:
      errorMessage = nil
      access.setEnabled(!access.isEnabled)
    case .register: chooseRoute()
    case .pushKey: show(.pushKey, selecting: .chooseKey)
    case .device(let key): show(.device(key), selecting: .unregister(key))
    case .copy: copyRegistrationInfo()
    case .chooseKey:
      guard let file = settings.chooseKeyFile() else { return }
      changeKey(orShow: .settingsSaveFailed) {
        try settings.pushKeys.importKey(from: file)
      }
    case .deleteKey:
      changeKey(orShow: .settingsPushKeyDeleteFailed) { try settings.pushKeys.delete() }
    case .unregister(let key): access.remove(key)
    case .decline(let candidate): access.decline(candidate)
    case .approve(let candidate):
      pendingSelection = .row(.close)
      access.approve(candidate)
    case .close: _ = goBack()
    case .renew, .registerBy, .route, .changeRoute: handleRoute(row)
    case .relay, .reinstallRelay, .deleteRelay, .forgetRelay, .retrySetup, .reopenBrowser,
      .openConnectedApplications:
      handleRelay(row)
    case .devicesHeader, .failure, .prompt, .pushStatus: break
    }
  }

  func handleRight() -> Bool {
    switch selectedRow {
    case .acceptance, .register, .route, .relay, .pushKey, .device: break
    case .registerBy where page == .choice: break
    default: return false
    }
    handleActivate()
    return true
  }

  func handleLeft() {
    if !goBack() { host.returnToRoot() }
  }

  func handleEscape() -> Bool { goBack() }

  func willLeave() {
    if let listener { access.removeListener(listener) }
    listener = nil
    cancelOverdue()
    leaveWork(for: nil)
  }

  private func goBack() -> Bool {
    switch page {
    case .list: return false
    case .choice: show(.list, selecting: .register)
    case .registration(let route, let isChange): leaveRegistration(by: route, isChange: isChange)
    case .change: show(.list, selecting: .route)
    case .relay:
      switch job {
      case .running(let operation, .authorizing), .failed(let operation, _, _):
        pendingSelection = .row(operation == .uninstall ? .deleteRelay : .reinstallRelay)
        installer?.leave()
      case .idle, .running(_, .working), .done: show(.list, selecting: .relay)
      }
    case .pushKey: show(.list, selecting: .pushKey)
    case .device(let key): show(.list, selecting: .device(key))
    }
    return true
  }

  func show(
    _ next: Page, selecting row: RemoteAccessRows.Kind? = nil, notice: String = ""
  ) {
    leaveWork(for: next)
    page = next
    self.notice = notice
    errorMessage = nil
    isCopied = false
    pendingSelection = row.map { .row($0) } ?? .automatic
    settleRelayJob()
    host.requestRebuild(refocus: true)
  }

  private func leaveWork(for next: Page?) {
    switch page {
    case .registration(let route, _):
      if case .registration(route, _) = next { return }
      if route == .relay { installer?.leave() }
      if case .registration = next { return }
      access.closeRegistration()
      placement = nil
      hasChangedRoute = false
    case .relay:
      if next == nil { installer?.leave() }
    case .list, .choice, .change, .pushKey, .device: break
    }
  }

  private func leaveRegistration(by route: RemoteRoute, isChange: Bool) {
    if case .running(let operation, .authorizing) = job {
      guard operation == .install else {
        installer?.leave()
        return
      }
      if isChange { return show(.change, selecting: .changeRoute(.relay)) }
    }
    if let device = access.newDevice {
      show(
        .list, selecting: .device(device.deviceKey),
        notice: l10n.format(.settingsRemoteAccessRegistered, device.name))
    } else if isChange {
      show(.list, selecting: .route)
    } else if access.routeChoice == .ask {
      show(.choice, selecting: .registerBy(route))
    } else {
      show(.list, selecting: .register)
    }
  }

  func rebuildKeepingSelection() {
    pendingSelection = pendingSelection ?? selectedRow.map { .row($0) } ?? .automatic
    host.requestRebuild()
  }

  private func copyRegistrationInfo() {
    guard let text = try? access.registrationInfo?.text() else { return }
    AppPasteboard.copy(text)
    isCopied = true
    rebuildKeepingSelection()
  }

  private func changeKey(orShow failure: L10nKey, _ change: () throws -> Void) {
    do {
      try change()
      errorMessage = nil
    } catch {
      errorMessage = RemoteAccessRows.keyFailure(error, otherwise: failure, l10n: l10n)
    }
    rebuildKeepingSelection()
  }
}
