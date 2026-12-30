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
    case modelSwitch(effort: String?)
  }

  let scene: Scene
  let policy: HarnessEffortPolicy

  var currentEffort: String? {
    switch scene {
    case .newSession: nil
    case .reconnect(_, let effort), .modelSwitch(let effort): effort
    }
  }

  var requiredChoice: HarnessEffortChoice? {
    guard case .newSession(let choice?) = scene, choice.isRequired else { return nil }
    return choice
  }

  func decision(kind: HarnessAgentKind, model: String?) -> HarnessEffortDecision {
    switch scene {
    case .newSession(let choice?) where choice.kind == kind && choice.model == model:
      return choice.isRequired ? .sendRequired(choice) : .send(choice.effort)
    case .reconnect(let savedModel, let effort) where savedModel == model:
      return effort.map(HarnessEffortDecision.send) ?? .keep
    case .newSession, .reconnect, .modelSwitch:
      if let model, let effort = policy.defaults[kind]?[model] { return .send(effort) }
      return currentEffort == nil ? .keep : .sendCLISetting
    }
  }
}
