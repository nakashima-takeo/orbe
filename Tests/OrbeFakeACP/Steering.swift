import Foundation

private enum SteerReply: Equatable {
  case accept
  case acceptAfter(path: String)
  case outcome(String)
  case error
  case hang
  case silent

  init(script: String) {
    let line = script.split(separator: "\n").first { $0.hasPrefix("!steer ") }.map(String.init)
    let (name, argument) = splitHeadAndTail(splitHeadAndTail(line ?? "").1)
    switch name {
    case "after": self = .acceptAfter(path: argument)
    case "outcome": self = .outcome(argument)
    case "error": self = .error
    case "hang": self = .hang
    case "silent": self = .silent
    default: self = .accept
    }
  }
}

extension FakeACPServer {
  func handleSteering(id: Any, session: FakeSession, text: String) {
    guard config.supportsSteering else {
      sendError(id: id, code: -32601, message: "method not found: _session/steering")
      return
    }
    reply(to: text, id: id) {
      let isRead = !self.hasUnansweredRequest
      let accepted = session.steer(text, isRead: isRead) { _ in
        if isRead { self.config.sessionMemory?.hear(text, in: session.id) }
        self.sendResult(id: id, result: ["outcome": "injected"])
      }
      if !accepted { self.sendResult(id: id, result: ["outcome": "promptRequired"]) }
    }
  }

  func handleOverlappingPrompt(id: Any, session: FakeSession, text: String) {
    guard !isHandlingPermission else {
      sendError(id: id, code: -32603, message: "the running prompt is waiting for a permission")
      return
    }
    let answersPrevious = SteerReply(script: text) != .silent
    reply(to: text, id: id) {
      let accepted = session.steer(text, promptId: id, isRead: true) {
        self.config.sessionMemory?.hear(text, in: session.id)
        if answersPrevious { self.sendResult(id: $0, result: ["stopReason": "end_turn"]) }
      }
      if !accepted { self.sendError(id: id, code: -32603, message: "no running turn") }
    }
  }

  private func reply(to text: String, id: Any, accept: @escaping () -> Void) {
    switch SteerReply(script: text) {
    case .accept, .silent: accept()
    case .acceptAfter(let path):
      DispatchQueue.global().async {
        waitForFile(path)
        accept()
      }
    case .outcome(let outcome): sendResult(id: id, result: ["outcome": outcome])
    case .error: sendError(id: id, code: -32603, message: "steering failed")
    case .hang: break
    }
  }
}
