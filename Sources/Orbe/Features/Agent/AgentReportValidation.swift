import Foundation
import OrbeSessionLog
import OrbeTerminalWire

// report.sock にも、端末ホストに預けた値にも、Orbe 以外のプログラムが書ける。
extension AgentHookReport {
  var validated: AgentHookReport? {
    guard state == Self.clearedState || AgentReport.states.contains(state),
      AgentSession.isValidCommand(agent), sessionId.map(AgentSessionId.isSafe) ?? true
    else { return nil }
    var report = self
    let message = message.flatMap {
      AgentMessage(text: $0, source: messageSource, questions: questions ?? []).validated
    }
    report.message = message?.text
    report.messageSource = message?.source
    report.questions = message?.questions
    report.turnId = turnId.flatMap { AgentSessionId.isSafe($0) ? $0 : nil }
    report.reason = reason.flatMap(AgentReportText.sanitized)
    report.completion?.message = completion?.message.flatMap(AgentReportText.sanitized)
    return report
  }
}

extension ProgramStatus {
  var validated: ProgramStatus {
    var status = self
    status.message = message.flatMap(AgentReportText.sanitized)
    return status
  }
}

extension AgentSession {
  private static let commandLimit = 64

  static func isValidCommand(_ command: String) -> Bool {
    !command.isEmpty && command.utf8.count <= commandLimit
      && command.unicodeScalars.allSatisfy { $0.properties.generalCategory != .control }
  }
}

extension AgentReport {
  static let states: Set = ["idle", "working", "waiting", "done"]

  func validated(of command: String, receivedAt: Date) -> AgentReport? {
    guard Self.states.contains(state) else { return nil }
    return AgentReport(
      state: state, message: message?.validated,
      stateChangedAt: Self.time(stateChangedAt, receivedAt: receivedAt),
      notified: validatedNotified(of: command, receivedAt: receivedAt),
      ending: validatedEnding(of: command))
  }

  private func validatedEnding(of command: String) -> Ending? {
    guard isRunning, AgentCatalog.profile(command)?.programStatus.decides == .hookGaps,
      case .reported(let message)? = ending
    else { return nil }
    return .reported(message?.validated)
  }

  private func validatedNotified(of command: String, receivedAt: Date) -> Notified {
    switch notified {
    case .nothing: return .nothing
    case .wait: return state == "waiting" ? .wait : .nothing
    case .waitEnded(let end): return .waitEnded(at: Self.time(end, receivedAt: receivedAt))
    case .state(let turn):
      // hook では分からないことだけを通知が決める CLI に残すと、hook の報告が状態を動かせなくなる。
      guard AgentCatalog.profile(command)?.programStatus.decides == .state else { return .nothing }
      return .state(turn.validated(receivedAt: receivedAt))
    }
  }

  // 範囲を外れた時刻は、経過時間の計算を溢れさせ、読み返せない行を寿命ログに残す。
  static func time(_ reportedAt: Date?, receivedAt: Date) -> Date {
    guard let reportedAt, reportedAt.timeIntervalSince1970 >= 0, reportedAt <= receivedAt
    else { return receivedAt }
    return reportedAt
  }
}

extension AgentReport.Message {
  fileprivate var validated: AgentReport.Message? {
    switch self {
    case .text(let message): message.validated.map(Self.text)
    case .turnFailed(let detail): .turnFailed(detail: detail.flatMap(AgentReportText.sanitized))
    }
  }
}

extension AgentReport.Turn {
  fileprivate func validated(receivedAt: Date) -> AgentReport.Turn {
    var turn = self
    turn.completion?.sessionId = AgentSession.sanitized(completion?.sessionId)
    turn.completion?.message = completion?.message?.validated
    turn.question = question?.validated
    turn.endedAt = endedAt.map { AgentReport.time($0, receivedAt: receivedAt) }
    return turn
  }
}

extension AgentMessage {
  private static let sources: Set = ["tool", "notification"]

  fileprivate var validated: AgentMessage? {
    AgentReportText.sanitized(text).map {
      AgentMessage(
        text: $0, source: source.flatMap { Self.sources.contains($0) ? $0 : nil },
        questions: AgentHookReport.Question.sanitized(questions) ?? [])
    }
  }
}
