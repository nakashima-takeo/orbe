import Foundation
import OrbeTerminalWire

struct AgentRun: Equatable {
  enum Phase { case working, waiting, ended }

  // 待ちが終わってから、承認とすれ違った Notification フックは遅くて 1.43 秒、次の待ちの Notification フックは早くて 6.14 秒で届く（実測）。
  static let crossingWindow: TimeInterval = 5

  var phase: Phase
  var waitStartedAt: Date?
  var waitEndedAt: Date?
  var endedAt: Date?
}

extension AgentRun {
  init(_ state: ProgramStatus.State, after prior: AgentRun?, at date: Date) {
    phase =
      switch state {
      case .working: .working
      case .blocked: .waiting
      case .done, .error, .idle, .clear: .ended
      }
    if phase == .waiting {
      waitStartedAt = prior?.phase == .waiting ? prior?.waitStartedAt : date
    }
    waitEndedAt = prior?.phase == .waiting && phase != .waiting ? date : prior?.waitEndedAt
    endedAt = phase == .ended ? date : prior?.endedAt
  }

  var isOngoing: Bool { phase != .ended }

  // 端末ホストが詰まると、終わりの通知が、先に送られた hook の報告より前に並ぶ。
  func hasEnded(since date: Date) -> Bool { endedAt.map { date <= $0 } ?? false }

  func outranks(_ hookReport: AgentHookReport, at date: Date) -> Bool {
    let isNotification = hookReport.messageSource == "notification"
    switch hookReport.state {
    // 続きのターンが始まった後に、前のターンの中断の報告が届くことがある。
    case "idle": return isOngoing
    case "working": return phase == .waiting || !isOngoing && hasEnded(since: date)
    case "waiting" where phase == .waiting: return isNotification || hookReport.message == nil
    // CLI は、hook の報告が受け取られるのを待たずに、待ちの始まりと終わりを通知することがある。
    case "waiting":
      if hasEnded(since: date) { return true }
      guard let waitEndedAt else { return false }
      return date <= waitEndedAt
        || isNotification && date.timeIntervalSince(waitEndedAt) <= Self.crossingWindow
    default: return false
    }
  }
}
