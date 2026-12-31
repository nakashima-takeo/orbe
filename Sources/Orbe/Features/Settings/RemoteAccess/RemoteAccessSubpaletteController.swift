import SwiftUI

@MainActor
final class RemoteAccessSubpaletteController: SettingsSubpaletteController {
  enum Page: Equatable {
    case list
    case registration
    case device(Data)
  }

  let id: SettingsSubpaletteID = .remoteAccess

  private let access: RemoteAccess
  private let host: SettingsSubpaletteHost
  private var page: Page = .list
  private var rows: [RemoteAccessRows.Kind] = []
  private var pendingSelection: RemoteAccessRows.Kind?
  private var notice = ""
  private var errorMessage: String?
  private var isCopied = false
  private var listener: UUID?

  init(access: RemoteAccess, host: SettingsSubpaletteHost) {
    self.access = access
    self.host = host
    pendingSelection = access.devices.isEmpty ? .register : .acceptance
    listener = access.addListener { [weak self] in self?.handle($0) }
  }

  nonisolated static func entry(for access: RemoteAccess) -> SettingsSubpaletteEntry {
    SettingsSubpaletteEntry(
      id: .remoteAccess, labelKey: .settingsRemoteAccessLabel,
      searchKeywordKeys: [.settingsRemoteAccessNote],
      detail: { $0.string(.settingsRemoteAccessNote) },
      makeController: { RemoteAccessSubpaletteController(access: access, host: $0) })
  }

  private var l10n: LocalizationStore { host.localization }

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
    if case .device(let key) = page, shownDevice == nil {
      page = .list
      pendingSelection = .device(key)
    }
    if case .device(let key)? = pendingSelection,
      !access.devices.contains(where: { $0.deviceKey == key })
    {
      pendingSelection = rowAfterUnregistering
    }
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
    if let index = rows.firstIndex(of: pending), palette.rows[index].enabled { return index }
    return palette.rows.firstIndex(where: \.enabled)
  }

  private func renderPage(into palette: PaletteModel) -> [RemoteAccessRows.Row] {
    switch page {
    case .list:
      palette.breadcrumb = l10n.string(.settingsRemoteAccessBreadcrumb)
      palette.caption = notice
      palette.hint = l10n.string(.settingsRemoteAccessListHint)
      return RemoteAccessRows.list(access, l10n: l10n)
    case .registration:
      palette.breadcrumb = l10n.string(.settingsRemoteAccessRegisterBreadcrumb)
      palette.caption = ""
      palette.hint = l10n.string(.settingsRemoteAccessActionHint)
      let state = RemoteRegistrationState(access, l10n: l10n)
      palette.customBody = AnyView(RemoteRegistrationView(state: state, clock: access.clock))
      return RemoteAccessRows.registration(state, isCopied: isCopied, l10n: l10n)
    case .device:
      guard let device = shownDevice else { return [] }
      palette.breadcrumb = l10n.format(.settingsRemoteAccessDeviceBreadcrumb, device.name)
      palette.caption = RemoteAccessRows.deviceNote(device, now: access.date(), l10n: l10n)
      palette.hint = l10n.string(.settingsRemoteAccessActionHint)
      return RemoteAccessRows.device(errorMessage: errorMessage, l10n: l10n)
    }
  }

  func handleActivate() {
    guard host.isRowEnabled(at: host.selectedIndex), let row = selectedRow else { return }
    switch row {
    case .acceptance: access.setEnabled(!access.isEnabled)
    case .register:
      access.offerRegistration()
      show(.registration, selecting: .copy)
    case .device(let key): show(.device(key), selecting: .unregister)
    case .copy: copyRegistrationInfo()
    case .renew:
      isCopied = false
      access.offerRegistration()
    case .unregister: unregister()
    case .devicesHeader, .failure: break
    }
  }

  func handleRight() -> Bool {
    switch selectedRow {
    case .acceptance, .register, .device:
      handleActivate()
      return true
    default: return false
    }
  }

  func handleLeft() {
    if !goBack() { host.returnToRoot() }
  }

  func handleEscape() -> Bool { goBack() }

  func willLeave() {
    if let listener { access.removeListener(listener) }
    listener = nil
    if page == .registration { access.withdrawOffer() }
  }

  private func goBack() -> Bool {
    switch page {
    case .list: return false
    case .registration: show(.list, selecting: .register)
    case .device(let key): show(.list, selecting: .device(key))
    }
    return true
  }

  private func show(
    _ next: Page, selecting selection: RemoteAccessRows.Kind, notice: String = ""
  ) {
    let previous = page
    page = next
    self.notice = notice
    errorMessage = nil
    isCopied = false
    pendingSelection = selection
    if previous == .registration { access.withdrawOffer() }
    host.requestRebuild(refocus: true)
  }

  private func handle(_ change: RemoteAccess.Change) {
    if case .registered(let device) = change, page == .registration {
      show(
        .list, selecting: .device(device.deviceKey),
        notice: l10n.format(.settingsRemoteAccessRegistered, device.name))
    } else {
      rebuildKeepingSelection()
    }
  }

  private func rebuildKeepingSelection() {
    pendingSelection = pendingSelection ?? selectedRow
    host.requestRebuild()
  }

  private func copyRegistrationInfo() {
    guard let text = try? access.registrationInfo?.text() else { return }
    AppPasteboard.copy(text)
    isCopied = true
    rebuildKeepingSelection()
  }

  private func unregister() {
    guard case .device(let key) = page else { return }
    do {
      try access.remove(key)
      show(.list, selecting: .device(key))
    } catch {
      errorMessage = l10n.format(
        .settingsRemoteAccessUnregisterFailed, error.localizedDescription)
      rebuildKeepingSelection()
    }
  }
}
