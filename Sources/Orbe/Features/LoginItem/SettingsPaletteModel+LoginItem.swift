import Foundation

extension SettingsPaletteModel {
  func bindLoginItem() {
    loginItem?.onUpdate = { [weak self] in
      guard let self, case .root = self.mode else { return }
      self.rebuild()
    }
  }

  func loginItemRowItem() -> PaletteModel.RowItem {
    let value: L10nKey?
    let note: L10nKey
    switch loginItem?.status {
    case .on: (value, note) = (.settingsToggleOn, .settingsLoginItemNote)
    case .off: (value, note) = (.settingsToggleOff, .settingsLoginItemNote)
    case .disabledInSystemSettings:
      (value, note) = (.settingsLoginItemDisabled, .settingsLoginItemDisabledNote)
    case nil: (value, note) = (nil, .settingsLoginItemNote)
    }
    let label = localization.string(.settingsLoginItemLabel)
    let changeFailed = loginItem?.changeFailed == true
    return PaletteModel.RowItem(
      label: value.map { label + "  " + localization.string($0) } ?? label,
      failure: changeFailed,
      detail: localization.string(changeFailed ? .settingsLoginItemChangeFailed : note))
  }
}
