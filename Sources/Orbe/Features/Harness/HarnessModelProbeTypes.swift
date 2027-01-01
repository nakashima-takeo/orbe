enum HarnessModelProbeStatus: Equatable, Sendable {
  case idle
  case fetching
  case failed(String, key: L10nKey? = nil)

  func failureMessage(_ l10n: LocalizationStore) -> String? {
    guard case .failed(let message, let key) = self else { return nil }
    return key.map(l10n.string) ?? message
  }
}

enum HarnessModelProbeCondition: Equatable, Sendable {
  case always
  case modelsMissing
  case effortsMissing(model: String)
  case modelsOrEffortsMissing
}

enum HarnessModelProbeResult: Equatable, Sendable {
  case fetched(
    HarnessModelChoice, origin: HarnessModelCacheOrigin = .acp,
    efforts: [String: HarnessEffortCandidates] = [:])
  case alreadyAvailable(HarnessModelChoice?, efforts: [String: HarnessEffortCandidates])
  case invalidated
  case failed(String, key: L10nKey? = nil)

  var failureReason: String? {
    switch self {
    case .failed(let reason, _): reason
    case .invalidated: HarnessMessages.modelProbeCancelled
    case .fetched, .alreadyAvailable: nil
    }
  }

  var efforts: [String: HarnessEffortCandidates]? {
    switch self {
    case .fetched(_, _, let efforts), .alreadyAvailable(_, let efforts): efforts
    case .failed, .invalidated: nil
    }
  }
}
