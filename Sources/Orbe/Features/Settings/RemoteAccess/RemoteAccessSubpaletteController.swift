import SwiftUI

struct RemoteAccessSettings {
  let access: RemoteAccess
  let pushKeys: PushKeyStore
  let chooseKeyFile: @MainActor () -> URL?
}

@MainActor
final class RemoteAccessSubpaletteController: SettingsSubpaletteController {
  enum Page: Equatable {
    case list
    case registration
    case pushKey
    case device(Data)
  }

  let id: SettingsSubpaletteID = .remoteAccess

  private let settings: RemoteAccessSettings
  private let host: SettingsSubpaletteHost
  private var page: Page = .list
  private var rows: [RemoteAccessRows.Kind] = []
  private var pendingSelection: RemoteAccessRows.Kind?
  private var notice = ""
  private var errorMessage: String?
  private var isCopied = false
  private var listener: UUID?

  init(settings: RemoteAccessSettings, host: SettingsSubpaletteHost) {
    self.settings = settings
    self.host = host
    let access = settings.access
    pendingSelection = access.devices.isEmpty ? .register : .acceptance
    listener = access.addListener { [weak self] in self?.handle($0) }
  }

  nonisolated static func entry(for settings: RemoteAccessSettings) -> SettingsSubpaletteEntry {
    SettingsSubpaletteEntry(
      id: .remoteAccess, labelKey: .settingsRemoteAccessLabel,
      searchKeywordKeys: [.settingsRemoteAccessNote, .settingsPushKey],
      detail: { $0.string(.settingsRemoteAccessNote) },
      makeController: { RemoteAccessSubpaletteController(settings: settings, host: $0) })
  }

  private var access: RemoteAccess { settings.access }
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
      return RemoteAccessRows.list(settings, l10n: l10n)
    case .registration:
      palette.breadcrumb = l10n.string(.settingsRemoteAccessRegisterBreadcrumb)
      palette.caption = ""
      palette.hint = l10n.string(.settingsRemoteAccessActionHint)
      let state = RemoteRegistrationState(access, l10n: l10n)
      palette.customBody = AnyView(RemoteRegistrationView(state: state, clock: access.clock))
      return RemoteAccessRows.registration(state, isCopied: isCopied, l10n: l10n)
    case .pushKey:
      palette.breadcrumb = l10n.string(.settingsPushKeyBreadcrumb)
      palette.caption = l10n.string(.settingsPushKeyNote)
      palette.hint = l10n.string(.settingsRemoteAccessActionHint)
      return RemoteAccessRows.pushKeyPage(settings, errorMessage: errorMessage, l10n: l10n)
    case .device:
      guard let device = shownDevice else { return [] }
      palette.breadcrumb = l10n.format(.settingsRemoteAccessDeviceBreadcrumb, device.name)
      palette.caption = RemoteAccessRows.deviceNote(device, now: access.date(), l10n: l10n)
      palette.hint = l10n.string(.settingsRemoteAccessActionHint)
      return RemoteAccessRows.device(
        device, errorMessage: errorMessage, now: access.date(), l10n: l10n)
    }
  }

  func handleActivate() {
    guard host.isRowEnabled(at: host.selectedIndex), let row = selectedRow else { return }
    switch row {
    case .acceptance: access.setEnabled(!access.isEnabled)
    case .register:
      access.offerRegistration()
      show(.registration, selecting: .copy)
    case .pushKey: show(.pushKey, selecting: .chooseKey)
    case .device(let key): show(.device(key), selecting: .unregister)
    case .copy: copyRegistrationInfo()
    case .renew:
      isCopied = false
      access.offerRegistration()
    case .chooseKey:
      guard let file = settings.chooseKeyFile() else { return }
      changeKey(orShow: .settingsRemoteAccessSaveFailed) {
        try settings.pushKeys.importKey(from: file)
      }
    case .deleteKey:
      changeKey(orShow: .settingsPushKeyDeleteFailed) { try settings.pushKeys.delete() }
    case .unregister: unregister()
    case .devicesHeader, .failure, .pushStatus: break
    }
  }

  func handleRight() -> Bool {
    switch selectedRow {
    case .acceptance, .register, .pushKey, .device:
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
    case .pushKey: show(.list, selecting: .pushKey)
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

  private func changeKey(orShow failure: L10nKey, _ change: () throws -> Void) {
    do {
      try change()
      errorMessage = nil
    } catch {
      errorMessage = RemoteAccessRows.keyFailure(error, otherwise: failure, l10n: l10n)
    }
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
