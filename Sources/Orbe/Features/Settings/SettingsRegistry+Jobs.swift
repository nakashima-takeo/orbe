import Foundation
import OrbeJobCore

/// ジョブとステップのどちらにも指定が無いときの、AI のステップのポリシー（`job-default-*`）。
/// 設定画面には行を持たない。
extension SettingsRegistry {
  static let jobDefaults: [SettingDescriptor] = [
    SettingDescriptor(
      id: .jobDefaultApprovalPolicy, key: "job-default-approval-policy",
      labelKey: .settingsJobDefaultApprovalPolicy, activation: .drillIn,
      defaultValue: { HarnessApprovalPolicy.auto.settingValue },
      domain: .enumeration(
        values: { HarnessApprovalPolicy.allCases.map(\.rawValue) }, dropsInvalidOnDecode: true),
      guiConf: nil,
      display: { v, store in
        HarnessApprovalPolicy(settingValue: v).map { store.string($0.labelKey) } ?? ""
      },
      unsetPlaceholderKey: nil),
    SettingDescriptor(
      id: .jobDefaultInteractionPolicy, key: "job-default-interaction-policy",
      labelKey: .settingsJobDefaultInteractionPolicy, activation: .drillIn,
      defaultValue: { HarnessPolicies.Interaction.wait.settingValue },
      domain: .enumeration(
        values: { HarnessPolicies.Interaction.allCases.map(\.rawValue) },
        dropsInvalidOnDecode: true),
      guiConf: nil,
      display: { v, _ in if case .string(let s) = v { s } else { "" } },
      unsetPlaceholderKey: nil),
    SettingDescriptor(
      id: .jobDefaultInteractionTimeout, key: "job-default-interaction-timeout",
      labelKey: .settingsJobDefaultInteractionTimeout, activation: .stepper,
      defaultValue: { .int(24 * 60 * 60) },
      domain: .intRange(1...31_536_000, step: 1, unit: "s"),
      guiConf: nil,
      display: secondsLabel, unsetPlaceholderKey: nil),
  ]
}

extension HarnessPolicies.Interaction: SettingConvertible {
  init?(settingValue: SettingValue) {
    guard case .string(let raw) = settingValue else { return nil }
    self.init(rawValue: raw)
  }

  var settingValue: SettingValue { .string(rawValue) }
}
