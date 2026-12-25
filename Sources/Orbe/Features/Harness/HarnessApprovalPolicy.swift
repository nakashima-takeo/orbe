import Foundation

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

  var jaLabel: String { L10n.string(labelKey, .ja) }

  var saferFallbackPolicies: [HarnessApprovalPolicy] {
    switch self {
    case .never: [.auto, .ask]
    case .auto: [.ask]
    case .ask: []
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
