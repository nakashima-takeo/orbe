import Foundation

extension SettingsPaletteModel {
  func loginItemRowItem() -> PaletteModel.RowItem {
    let value: L10nKey
    let note: L10nKey
    switch loginItemStatus {
    case .on: (value, note) = (.settingsToggleOn, .settingsLoginItemNote)
    case .off: (value, note) = (.settingsToggleOff, .settingsLoginItemNote)
    case .disabledInSystemSettings:
      (value, note) = (.settingsLoginItemDisabled, .settingsLoginItemDisabledNote)
    }
    return PaletteModel.RowItem(
      label: localization.string(.settingsLoginItemLabel) + "  " + localization.string(value),
      failure: loginItemChangeFailed,
      detail: localization.string(loginItemChangeFailed ? .settingsLoginItemChangeFailed : note))
  }

  func activateLoginItemRow() {
    guard let loginItem else { return }
    let shown = loginItemStatus
    readLoginItemStatus()
    if loginItemStatus == shown {
      switch shown {
      case .on, .off:
        let target: LoginItem.Status = shown == .on ? .off : .on
        loginItemStatus = loginItem.turn(on: target == .on)
        loginItemChangeFailed = loginItemStatus == shown
      case .disabledInSystemSettings:
        loginItem.openSystemSettings()
      }
    }
    rebuild()
  }

  func refreshLoginItem() {
    guard loginItem != nil else { return }
    readLoginItemStatus()
    if case .root = mode { rebuild() }
  }

  private func readLoginItemStatus() {
    loginItemStatus = loginItem?.status ?? .off
    loginItemChangeFailed = false
  }
}
