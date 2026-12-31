extension ControlError {
  init(_ refusal: InstructionRefusal) {
    let message =
      switch refusal {
      case .noAgent: "no agent running in the tab"
      case .leftInput: "agent not at its input field (tab at the shell or on another screen)"
      case .catchingUp: "tab reconnecting (agent state not up to date; retry in a moment)"
      case .busy(let state):
        "agent busy (state: \(state); answer a waiting agent with send_key)"
      case .notMounted: "tab not mounted"
      case .starting: "tab starting (shell not running yet; retry in a moment)"
      case .atPrompt: "no agent running (tab at the shell prompt)"
      case .restoringScreen: "tab reconnecting (screen not restored yet; retry in a moment)"
      }
    self.init(code: -32000, message: message)
  }
}
