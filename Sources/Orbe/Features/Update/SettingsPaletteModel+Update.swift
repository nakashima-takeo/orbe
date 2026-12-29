import SwiftUI

extension SettingsPaletteModel {
  private enum UpdateRow: Int {
    case status = 0, version, autoCheck, autoDownload, autoInstall, checkNow
  }

  func rebuildUpdate() {
    guard let update else { return }
    render.fieldVisible = false
    render.fieldIsFilter = false
    render.breadcrumb = localization.string(.settingsUpdateBreadcrumb)
    render.placeholder = ""
    render.hint = localization.string(.settingsUpdateHint)
    render.rows = [
      PaletteModel.RowItem(
        label: "", customContent: AnyView(UpdateStatusCardRow(state: update))),
      PaletteModel.RowItem(
        label: "", enabled: false, customContent: AnyView(UpdateVersionRow(state: update))),
      toggleRow(.updateAutoCheckLabel, .updateAutoCheckSub, update.autoCheck),
      toggleRow(.updateAutoDownloadLabel, .updateAutoDownloadSub, update.autoDownload),
      toggleRow(.updateAutoInstallLabel, .updateAutoInstallSub, update.autoInstallOnQuit),
      PaletteModel.RowItem(
        label: "", customContent: AnyView(UpdateCheckNowRow(state: update))),
    ]
  }

  private func toggleRow(_ label: L10nKey, _ sub: L10nKey, _ isOn: Bool) -> PaletteModel.RowItem {
    PaletteModel.RowItem(
      label: "",
      customContent: AnyView(
        UpdateToggleRow(
          title: localization.string(label), subtitle: localization.string(sub), isOn: isOn)))
  }

  func activateUpdateRow() {
    guard let update, let row = UpdateRow(rawValue: render.selected) else { return }
    switch row {
    case .status:
      switch update.phase {
      case .readyToRestart: update.onRestartNow()
      case .failed: if update.canCheckNow { update.onCheckNow() }
      case .idle, .checking, .downloading, .upToDate: break
      }
    case .version:
      break
    case .autoCheck:
      update.autoCheck.toggle()
      setMode(.update, select: render.selected)
    case .autoDownload:
      update.autoDownload.toggle()
      setMode(.update, select: render.selected)
    case .autoInstall:
      update.autoInstallOnQuit.toggle()
      setMode(.update, select: render.selected)
    case .checkNow:
      guard update.canCheckNow else { return }
      update.onCheckNow()
    }
  }

  func rightArrowUpdateRow() {
    guard let update, let row = UpdateRow(rawValue: render.selected) else { return }
    switch row {
    case .autoCheck, .autoDownload, .autoInstall:
      activateUpdateRow()
    case .status:
      if case .readyToRestart = update.phase { update.onShowChanges() }
    case .version, .checkNow:
      break
    }
  }
}
