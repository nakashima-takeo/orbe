import Foundation

/// ハーネスの承認ポリシーサブパレット（固定 3 段階）の構築と確定。
extension SettingsPaletteModel {
  func rebuildHarnessApprovalPolicy() {
    render.fieldVisible = false
    render.fieldIsFilter = false
    render.breadcrumb = localization.string(.settingsHarnessApprovalPolicyBreadcrumb)
    render.placeholder = ""
    render.hint = localization.string(.settingsSubHintApply)

    let policies = HarnessApprovalPolicy.allCases
    currentRowIndex = policies.firstIndex(of: values.effHarnessApprovalPolicy)
    render.rows = policies.enumerated().map { index, policy in
      PaletteModel.RowItem(
        label: harnessApprovalPolicyMarker(index) + localization.string(policy.labelKey),
        detail: localization.string(policy.descriptionKey)
      )
    }
  }

  func confirmHarnessApprovalPolicy() {
    let policies = HarnessApprovalPolicy.allCases
    guard policies.indices.contains(render.selected) else { return }
    assign(SettingChange(SettingKeys.harnessApprovalPolicy, policies[render.selected]))
    returnToRoot()
  }

  private func harnessApprovalPolicyMarker(_ row: Int) -> String {
    row == currentRowIndex ? "● " : "  "
  }
}
