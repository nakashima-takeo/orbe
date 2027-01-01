struct HarnessEffortPolicy: Equatable, Sendable {
  var defaults: [HarnessAgentKind: [String: String]] = [:]
  var recommended: [HarnessAgentKind: [String: String]] = [:]
}

enum HarnessEffortDecision: Equatable, Sendable {
  case keep
  case send(String)
  case sendRequired(HarnessEffortChoice)
  case sendCLISetting
}

struct HarnessEffortRule: Equatable, Sendable {
  enum Scene: Equatable, Sendable {
    case newSession(HarnessEffortChoice?)
    case reconnect(model: String?, effort: String?)
    case modelSwitch(HarnessEffortChoice?, currentEffort: String?)
  }

  let scene: Scene
  let policy: HarnessEffortPolicy

  var currentEffort: String? {
    switch scene {
    case .newSession: nil
    case .reconnect(_, let effort), .modelSwitch(_, let effort): effort
    }
  }

  var requiredChoice: HarnessEffortChoice? {
    guard let choice = specifiedChoice, choice.isRequired else { return nil }
    return choice
  }

  private var specifiedChoice: HarnessEffortChoice? {
    switch scene {
    case .newSession(let choice), .modelSwitch(let choice, _): choice
    case .reconnect: nil
    }
  }

  func decision(kind: HarnessAgentKind, model: String?) -> HarnessEffortDecision {
    if let choice = specifiedChoice, choice.kind == kind, choice.model == model {
      return choice.isRequired ? .sendRequired(choice) : .send(choice.effort)
    }
    if case .reconnect(let savedModel, let effort) = scene, savedModel == model {
      return effort.map(HarnessEffortDecision.send) ?? .keep
    }
    if let model, let effort = policy.defaults[kind]?[model] { return .send(effort) }
    return currentEffort == nil ? .keep : .sendCLISetting
  }
}
