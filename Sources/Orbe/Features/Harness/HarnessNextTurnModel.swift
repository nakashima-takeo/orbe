struct HarnessModelTargetSelection: Equatable, Sendable {
  let kind: HarnessAgentKind
  let model: HarnessHandoffModelSelection

  var modelId: String? {
    switch model {
    case .explicit(let id): id
    case .cliDefault: nil
    }
  }

  var initialModelMode: HarnessACPInitialModelMode {
    switch model {
    case .explicit: .required
    case .cliDefault: .fallbackToCurrent
    }
  }

  func matches(kind: HarnessAgentKind, model: String?) -> Bool {
    self.kind == kind && (modelId == nil || modelId == model)
  }
}

struct HarnessNextTurnModel: Equatable, Sendable {
  enum Phase: Equatable, Sendable {
    case waiting
    case applying
    case failed(Failure)
  }

  struct Failure: Equatable, Sendable {
    let changesCLI: Bool
    let returnsInput: Bool
    let stopsTurn: Bool
  }

  let selection: HarnessModelTargetSelection
  var effort: String?
  var phase = Phase.waiting

  var effortChoice: HarnessEffortChoice? {
    guard let model = selection.modelId, let effort else { return nil }
    return HarnessEffortChoice(kind: selection.kind, model: model, effort: effort)
  }
}

extension HarnessNextTurnModel {
  var failureText: HarnessDisplayText? {
    guard case .failed(let failure) = phase else { return nil }
    let model = selection.modelId.map { HarnessTextSanitizer.sanitizeTitle($0) }
    let message: HarnessDisplayText =
      failure.changesCLI
      ? .formatString(.harnessBannerNextTurnConnectFailed, selection.kind.rawValue)
      : .formatString(.harnessBannerNextTurnSwitchFailed, model ?? selection.kind.rawValue)
    let guidance: L10nKey =
      switch (failure.stopsTurn, failure.returnsInput) {
      case (true, _): .harnessBannerNextTurnWorkStopped
      case (false, true): .harnessBannerNextTurnInputReturned
      case (false, false): .harnessBannerNextTurnContinue
      }
    return .joined(separator: "", [message, .key(guidance)])
  }
}
