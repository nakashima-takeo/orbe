import Foundation
import OrbeSound

extension SettingsPaletteModel {
  enum SoundCustomRow: Int {
    case doneSource, waitingSource, sameAsDoneToggle
  }

  var soundCustomRowOffset: Int { customSoundError == nil ? 0 : 1 }

  func soundCustomRowIndex(_ row: SoundCustomRow) -> Int { row.rawValue + soundCustomRowOffset }

  func soundCustomRow(at index: Int) -> SoundCustomRow? {
    SoundCustomRow(rawValue: index - soundCustomRowOffset)
  }

  func rebuildNotificationSoundCustom() {
    render.fieldVisible = false
    render.fieldIsFilter = false
    render.breadcrumb = "‹ " + localization.string(.settingsNotificationSoundCustom)
    render.placeholder = ""
    render.hint = localization.string(.settingsSoundCustomHint)
    currentRowIndex = nil

    let sameAsDone = values.effCustomSoundWaitingSameAsDone
    let waitingValue =
      sameAsDone
      ? localization.string(.settingsSoundCustomSameAsDoneValue)
      : (values.effCustomSoundWaiting?.name ?? localization.string(.settingsSoundCustomUnset))

    var rows: [PaletteModel.RowItem] = []
    if let customSoundError {
      rows.append(PaletteModel.RowItem(label: customSoundError, enabled: false, failure: true))
    }
    rows += [
      PaletteModel.RowItem(
        label: localization.string(.settingsSoundCustomDoneRow) + "  "
          + (values.effCustomSoundDone?.name ?? localization.string(.settingsSoundCustomUnset)),
        chevron: true),
      PaletteModel.RowItem(
        label: localization.string(.settingsSoundCustomWaitingRow) + "  " + waitingValue,
        chevron: !sameAsDone, enabled: !sameAsDone),
      PaletteModel.RowItem(
        label: localization.string(.settingsSoundCustomSameAsDone) + "  "
          + localization.string(sameAsDone ? .settingsToggleOn : .settingsToggleOff)),
    ]
    render.rows = rows
  }

  func activateNotificationSoundCustomRow() {
    guard let row = soundCustomRow(at: render.selected) else { return }
    switch row {
    case .doneSource: importCustomSound(for: .done, into: row)
    case .waitingSource: importCustomSound(for: .waiting, into: row)
    case .sameAsDoneToggle:
      customSoundError = nil
      assign(
        SettingChange(
          SettingKeys.notificationSoundCustomWaitingSameAsDone,
          !values.effCustomSoundWaitingSameAsDone))
      rebuild()
      render.place(soundCustomRowIndex(row))
    }
  }

  private func importCustomSound(for event: AgentSoundEvent, into row: SoundCustomRow) {
    customSoundError = nil
    var imported: CustomSoundSource?
    if let url = pickSoundFile?(), let result = importSoundFile?(url) {
      switch result {
      case .success(let source):
        assign(
          event == .done
            ? SettingChange(SettingKeys.notificationSoundCustomDone, source)
            : SettingChange(SettingKeys.notificationSoundCustomWaiting, source))
        imported = source
      case .failure(let error):
        customSoundError = customSoundErrorText(error, name: url.lastPathComponent)
      }
    }
    rebuild()
    render.place(soundCustomRowIndex(row))
    if let imported {
      playPreview(.imported(file: imported.file), event: event, target: .soundCustom(row))
    }
  }

  private func customSoundErrorText(_ error: SoundFileImporter.ImportError, name: String) -> String
  {
    switch error {
    case .unreadable: return localization.format(.settingsSoundCustomErrUnreadable, name)
    case .silent: return localization.format(.settingsSoundCustomErrSilent, name)
    case .storageFailed: return localization.string(.settingsSoundCustomErrStorage)
    }
  }
}
