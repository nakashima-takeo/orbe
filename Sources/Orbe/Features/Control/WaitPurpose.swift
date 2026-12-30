enum WaitPurpose {
  case event(tabId: Int?, kinds: Set<String>?, value: String?)
  case promptOutcome(tabId: Int)
  case agentReady(tabId: Int, launch: AgentLaunch)

  static func eventFilter(tabId: Int?, kinds: [String]?, value: String?) throws(ControlError)
    -> WaitPurpose
  {
    if let kinds {
      guard !kinds.isEmpty else { throw ControlError(code: -32602, message: "invalid kinds") }
      if let unknown = kinds.first(where: { !ControlEvent.kinds.contains($0) }) {
        throw ControlError(code: -32602, message: "unknown kind: \(unknown)")
      }
    }
    return .event(tabId: tabId, kinds: kinds.map(Set.init), value: value)
  }

  func matches(_ event: ControlEvent) -> Bool {
    switch self {
    case .event(let tabId, let kinds, let value):
      if let tabId, tabId != event.tabId { return false }
      if let kinds, !kinds.contains(event.kind) { return false }
      if let value, value != event.value { return false }
      return true
    case .promptOutcome(let tabId):
      if tabId != event.tabId { return false }
      switch event {
      case .agentState(_, let state, _, _, _):
        return state == nil || state == "done" || state == "waiting"
      case .tabClosed:
        return true
      default:
        return false
      }
    case .agentReady(let tabId, _):
      if tabId != event.tabId { return false }
      switch event {
      case .agentState(_, let state, _, _, _):
        return state == nil || state == "idle"
      case .tabClosed:
        return true
      default:
        return false
      }
    }
  }

  func reply(_ record: ControlEventRecord) -> Result<Any, ControlError> {
    switch (self, record.event) {
    case (.event, _):
      return .success(["event": record.toDict()])
    case (.promptOutcome, .agentState(_, _, let message, _, let failed)):
      var d: [String: Any] = [:]
      if let state = record.event.value { d["state"] = state }
      if let message { d["message"] = message }
      if failed { d["failed"] = true }
      return .success(d)
    case (.promptOutcome, _):
      return .failure(ControlError(code: -32004, message: "tab closed"))
    case (.agentReady(_, let launch), .agentState(_, _?, _, let sessionId, _)):
      var d = launch.toDict(ready: true)
      if let sessionId { d["agentSessionId"] = sessionId }
      return .success(d)
    case (.agentReady, _):
      return .failure(ControlError(code: -32000, message: "agent exited"))
    }
  }

  var timedOut: [String: Any] {
    switch self {
    case .event, .promptOutcome:
      return ["timedOut": true]
    case .agentReady(_, let launch):
      var d = launch.toDict(ready: false)
      d["timedOut"] = true
      return d
    }
  }
}
