import Foundation

/// ハーネスの既定 CLI サブパレット（先頭解除行＋固定 3 CLI）の構築と確定。
extension SettingsPaletteModel {
  func rebuildHarnessDefaultAgent() {
    render.fieldVisible = false
    render.fieldIsFilter = false
    render.breadcrumb = localization.string(.settingsHarnessDefaultAgentBreadcrumb)
    render.placeholder = ""
    render.hint = localization.string(.settingsSubHintApply)

    let kinds = HarnessAgentKind.allCases
    currentRowIndex =
      values.effHarnessDefaultAgent.flatMap { kinds.firstIndex(of: $0).map { $0 + 1 } } ?? 0

    var rows: [PaletteModel.RowItem] = [
      PaletteModel.RowItem(
        label: harnessDefaultAgentMarker(0)
          + values.harnessDefaultAgentResetRowLabel(localization))
    ]
    rows += kinds.enumerated().map { index, kind in
      PaletteModel.RowItem(label: harnessDefaultAgentMarker(index + 1) + kind.rawValue)
    }
    render.rows = rows
  }

  func confirmHarnessDefaultAgent() {
    if render.selected == 0 {
      assign(SettingChange(SettingKeys.harnessDefaultAgent, nil))
      returnToRoot()
      return
    }
    let kindIndex = render.selected - 1
    guard HarnessAgentKind.allCases.indices.contains(kindIndex) else { return }
    let kind = HarnessAgentKind.allCases[kindIndex]
    assign(SettingChange(SettingKeys.harnessDefaultAgent, kind.rawValue))
    returnToRoot()
  }

  private func harnessDefaultAgentMarker(_ row: Int) -> String {
    row == currentRowIndex ? "● " : "  "
  }
}
