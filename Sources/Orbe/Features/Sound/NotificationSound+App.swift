import OrbeSound

extension NotificationSound {
  var labelKey: L10nKey {
    switch self {
    case .glass: return .soundGlass
    case .pulse: return .soundPulse
    case .wood: return .soundWood
    case .air: return .soundAir
    case .emblem: return .soundEmblem
    case .reply: return .soundReply
    case .bounce: return .soundBounce
    case .arcade: return .soundArcade
    case .steel: return .soundSteel
    case .piano: return .soundPiano
    case .whistle: return .soundWhistle
    case .deep: return .soundDeep
    }
  }
}

extension AgentSoundEvent {
  var labelKey: L10nKey {
    switch self {
    case .done: return .agentStateDone
    case .waiting: return .agentStateWaiting
    }
  }

  var glyphKind: AgentStateIcon.Kind {
    switch self {
    case .done: return .done
    case .waiting: return .waiting
    }
  }
}
