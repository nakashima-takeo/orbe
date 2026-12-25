import Foundation
import OrbeSound

enum ResolvedSource: Equatable, Hashable {
  case synth(NotificationSound)
  case imported(file: String)

  var isSynth: Bool {
    if case .synth = self { return true }
    return false
  }
}

enum AgentSoundDecision {
  struct Plan: Equatable {
    let source: ResolvedSource
    let event: AgentSoundEvent
    let volume: Int
  }

  static func plan(event: AgentSoundEvent, settings: EffectiveSettings) -> Plan? {
    guard settings[SettingKeys.notificationSoundEnabled] else { return nil }
    return Plan(
      source: source(event: event, settings: settings), event: event,
      volume: settings[SettingKeys.notificationSoundVolume])
  }

  static func source(event: AgentSoundEvent, settings: EffectiveSettings) -> ResolvedSource {
    source(choice: settings[SettingKeys.notificationSound], event: event, settings: settings)
  }

  static func source(
    choice: AgentSoundChoice, event: AgentSoundEvent, settings: EffectiveSettings
  ) -> ResolvedSource {
    switch choice {
    case .preset(let sound):
      return .synth(sound)
    case .custom:
      guard let custom = customSource(event: event, settings: settings) else {
        return .synth(.default)
      }
      return .imported(file: custom.file)
    }
  }

  static func customSource(event: AgentSoundEvent, settings: EffectiveSettings)
    -> CustomSoundSource?
  {
    if event == .done || settings[SettingKeys.notificationSoundCustomWaitingSameAsDone] {
      return settings[SettingKeys.notificationSoundCustomDone]
    }
    return settings[SettingKeys.notificationSoundCustomWaiting]
  }
}
