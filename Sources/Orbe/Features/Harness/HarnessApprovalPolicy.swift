import Foundation

/// ハーネス会話におけるツール実行承認の 3 段階ポリシー。
enum HarnessApprovalPolicy: String, CaseIterable, Codable, Equatable, Sendable {
  case ask
  case auto
  case never

  var labelKey: L10nKey {
    switch self {
    case .ask: .harnessApprovalPolicyAsk
    case .auto: .harnessApprovalPolicyAuto
    case .never: .harnessApprovalPolicyNever
    }
  }

  var descriptionKey: L10nKey {
    switch self {
    case .ask: .harnessApprovalPolicyAskDesc
    case .auto: .harnessApprovalPolicyAutoDesc
    case .never: .harnessApprovalPolicyNeverDesc
    }
  }

  /// 履歴・エラー文言に記録する日本語表示名。
  var jaLabel: String {
    switch self {
    case .ask: "確認あり"
    case .auto: "自動判定"
    case .never: "確認なし"
    }
  }
}

extension HarnessApprovalPolicy: SettingConvertible {
  init?(settingValue: SettingValue) {
    guard case .string(let raw) = settingValue,
      let policy = HarnessApprovalPolicy(rawValue: raw)
    else {
      return nil
    }
    self = policy
  }

  var settingValue: SettingValue { .string(rawValue) }
}
