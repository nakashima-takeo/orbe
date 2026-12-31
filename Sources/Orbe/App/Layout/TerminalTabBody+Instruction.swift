enum InstructionRefusal: Equatable {
  case noAgent
  case returnedToShell
  case catchingUp
  case busy(state: String)
  case notMounted
  case starting
  case atPrompt
  case restoringScreen
}

extension TerminalTabBody {
  var acceptsInstruction: Bool {
    guard !isDormant else { return true }
    guard let agentReport else { return false }
    return !agentReport.isRunning && agentReport.returnedToShellAt == nil
  }

  var instructionRefusal: InstructionRefusal? {
    guard let agentReport else { return .noAgent }
    guard agentReport.returnedToShellAt == nil else { return .returnedToShell }
    return promptRefusal
  }

  var promptRefusal: InstructionRefusal? {
    guard !terminal.isCatchingUp else { return .catchingUp }
    if let agentReport, agentReport.isRunning { return .busy(state: agentReport.state) }
    guard terminal.acceptsInput else { return .notMounted }
    guard terminal.hasRunningShell else { return .starting }
    guard !terminal.isAtPrompt else { return .atPrompt }
    return terminal.passesInput ? nil : .restoringScreen
  }

  func submit(_ text: String) {
    terminal.paste(text)
    terminal.press(ControlKey.enter)
  }
}
