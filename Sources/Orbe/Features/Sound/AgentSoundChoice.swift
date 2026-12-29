import OrbeSound

enum AgentSoundChoice: Equatable {
  case preset(NotificationSound)
  case custom

  static let customRawValue = "custom"

  static let `default` = AgentSoundChoice.preset(.default)

  init?(rawValue: String) {
    if rawValue == Self.customRawValue {
      self = .custom
    } else if let sound = NotificationSound(rawValue: rawValue) {
      self = .preset(sound)
    } else {
      return nil
    }
  }

  var rawValue: String {
    switch self {
    case .preset(let sound): return sound.rawValue
    case .custom: return Self.customRawValue
    }
  }

  var labelKey: L10nKey {
    switch self {
    case .preset(let sound): return sound.labelKey
    case .custom: return .settingsNotificationSoundCustom
    }
  }

  static var allRawValues: [String] {
    NotificationSound.allCases.map(\.rawValue) + [customRawValue]
  }
}

extension AgentSoundChoice: SettingConvertible {
  init?(settingValue: SettingValue) {
    guard case .string(let raw) = settingValue, let choice = AgentSoundChoice(rawValue: raw) else {
      return nil
    }
    self = choice
  }
  var settingValue: SettingValue { .string(rawValue) }
}
