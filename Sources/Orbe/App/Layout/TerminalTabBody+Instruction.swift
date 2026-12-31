enum InstructionRefusal: Equatable {
  case noAgent
  case leftInput
  case catchingUp
  case busy(state: String)
  case notMounted
  case starting
  case atPrompt
  case restoringScreen
}

extension TerminalTabBody {
  var acceptsInstruction: Bool { isDormant || (absenceRefusal ?? busyRefusal) == nil }

  var instructionRefusal: InstructionRefusal? { absenceRefusal ?? promptRefusal }

  var promptRefusal: InstructionRefusal? {
    guard !terminal.isCatchingUp else { return .catchingUp }
    if let busyRefusal { return busyRefusal }
    guard terminal.acceptsInput else { return .notMounted }
    guard terminal.hasRunningShell else { return .starting }
    guard !terminal.isAtPrompt else { return .atPrompt }
    return terminal.passesInput ? nil : .restoringScreen
  }

  private var absenceRefusal: InstructionRefusal? {
    guard let agentReport else { return .noAgent }
    return agentReport.hasLeftInput ? .leftInput : nil
  }

  private var busyRefusal: InstructionRefusal? {
    if let agentReport, agentReport.isRunning { return .busy(state: agentReport.state) }
    // 状態をリセットしても、画面の確認は出たまま残る。
    let hasRequest = agent.requests.requests.contains(where: \.endsWithNotice)
    return hasRequest ? .busy(state: "waiting") : nil
  }

  func submit(_ text: String) {
    terminal.paste(text)
    terminal.press(ControlKey.enter)
  }
}
