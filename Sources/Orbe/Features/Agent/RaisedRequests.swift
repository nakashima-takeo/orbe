import Foundation
import OrbeTerminalWire

struct RaisedRequest: Equatable {
  // 画面への出方。
  enum Display {
    // フックが答えを待っていて、claude はまだ画面に出さない。
    case held
    // フックを終わらせたので、claude がこれから画面に出す。
    case appearing
    case shown
  }

  let agent: String
  let report: AgentRequestReport.Request
  let raisedAt: Date
  // 終わりを、エージェントの通知で知れる。
  let endsWithNotice: Bool
  fileprivate(set) var display: Display

  init(
    _ report: AgentRequestReport.Request, of agent: String, endsWithNotice: Bool,
    display: Display = .shown, receivedAt: Date
  ) {
    self.agent = agent
    raisedAt = AgentReport.time(report.raisedAt, receivedAt: receivedAt)
    var report = report
    report.raisedAt = raisedAt
    self.report = report
    self.endsWithNotice = endsWithNotice
    self.display = display
  }

  var id: String { report.id }
}

struct RaisedRequests: Equatable {
  struct Ended: Equatable {
    let id: String
    let ending: RequestEnding
  }

  // フックが報告した待ち。
  struct ReportedWait: Equatable {
    let sessionId: String?
    let since: Date
    // 待ちの間に、対応する確認が並びにあった。
    var hasRequest: Bool
  }

  private(set) var requests: [RaisedRequest]
  // 今画面に出ている待ちの文言。文言の無い待ちでは空。
  private(set) var notice: String?
  private(set) var reportedWait: ReportedWait?
  private var lastEndedAt: [String: Date] = [:]

  init(
    requests: [RaisedRequest] = [], notice: String? = nil, reportedWait: ReportedWait? = nil
  ) {
    self.requests = []
    self.notice = notice
    self.reportedWait = reportedWait
    requests.forEach { insert($0) }
  }

  var isEmpty: Bool { requests.isEmpty && notice == nil && reportedWait == nil }

  mutating func apply(
    _ report: TerminalReport, during run: AgentRun?, receivedAt: Date, holds: () -> Bool
  ) -> [Ended] {
    switch report {
    case .hook(let bytes):
      if let report = AgentHookReport(bytes)?.validated {
        return apply(report, at: AgentReport.time(report.reportedAt, receivedAt: receivedAt))
      }
      if let report = AgentRequestReport(bytes)?.validated {
        return raise(report, during: run, receivedAt: receivedAt, holds: holds)
      }
      return SubagentToolEndReport(bytes).map { apply($0, receivedAt: receivedAt) } ?? []
    case .programStatus(let status, let reportedAt):
      return apply(
        status.validated, during: run, at: AgentReport.time(reportedAt, receivedAt: receivedAt))
    case .commandEnd(let reportedAt):
      return endNoticed(
        .agentEnded, at: AgentReport.time(reportedAt, receivedAt: receivedAt))
    }
  }

  mutating func end(_ id: String, _ ending: RequestEnding, at date: Date) -> [Ended] {
    remove(ending, at: date) { $0.id == id }
  }

  mutating func endAll(_ ending: RequestEnding) -> [Ended] {
    let ended = requests.map { Ended(id: $0.id, ending: ending) }
    self = RaisedRequests()
    return ended
  }

  mutating func endUnshown(_ ending: RequestEnding, at date: Date) -> [Ended] {
    remove(ending, at: date) { $0.display != .shown }
  }

  // まだ画面に出ていない確認のうち、先に始まったもの。
  var firstUnshown: RaisedRequest? { requests.first { $0.display != .shown } }

  var hasHeld: Bool { requests.contains { $0.display == .held } }

  // 画面に出させた確認の ID を返す。
  mutating func showHeld(where isShowing: (RaisedRequest) -> Bool = { _ in true }) -> [String] {
    var ids: [String] = []
    for index in requests.indices
    where requests[index].display == .held && isShowing(requests[index]) {
      requests[index].display = .appearing
      ids.append(requests[index].id)
    }
    return ids
  }

  // タブの待ちに対応する、画面に出ている確認。
  func awaited(during run: AgentRun?) -> RaisedRequest? {
    let shown = requests.filter { $0.display == .shown }
    guard run?.phase == .waiting else {
      guard let reportedWait, reportedWait.hasRequest else { return nil }
      return shown.last { $0.report.sessionId == reportedWait.sessionId }
    }
    let ofTab = shown.filter { !$0.report.isDetached }
    // 背景の会話をタブで開き直すと、その待ちの通知もタブに届く。
    return ofTab.first { noticeMatch($0.report) == .same } ?? ofTab.first
      ?? shown.last { noticeMatch($0.report) == .same }
  }

  // 対応する確認の無い待ちが始まった時刻。
  func uncoveredSince(_ report: AgentReport, during run: AgentRun?) -> Date? {
    if let run, run.phase == .waiting {
      guard awaited(during: run) == nil else { return nil }
      // タブは、その前から、背景の会話の待ちのことがある。
      let startedAt = run.waitStartedAt ?? report.stateChangedAt
      return lastEndedAt.values.reduce(max(startedAt, report.stateChangedAt), max)
    }
    guard let reportedWait else { return report.stateChangedAt }
    return reportedWait.hasRequest ? nil : reportedWait.since
  }

  // 端末ホストは、反映の答えを受け取る前に切れると、同じ報告をもう一度渡す。
  private mutating func insert(_ request: RaisedRequest) {
    guard !requests.contains(where: { $0.id == request.id }) else { return }
    requests.append(request)
  }

  private mutating func raise(
    _ report: AgentRequestReport, during run: AgentRun?, receivedAt: Date, holds: () -> Bool
  ) -> [Ended] {
    let isDetached = report.request.isDetached
    let isSubagent = report.request.isSubagent
    let isShown = !isSubagent || isOnScreen(report.request, during: run)
    // claude が端末へ状態を通知しなければ、画面に出した後の終わりを知れない。
    guard isShown || run != nil && holds() else {
      return [Ended(id: report.request.id, ending: .agentEnded)]
    }
    let request = RaisedRequest(
      report.request, of: report.agent,
      endsWithNotice: isSubagent || !isDetached && run?.phase == .waiting,
      display: isShown ? .shown : .held, receivedAt: receivedAt)
    let hasEnded =
      switch run?.phase {
      case .working: !isSubagent
      case .ended: run?.hasEnded(since: request.raisedAt) == true
      case .waiting, nil: false
      }
    guard isDetached || !hasEnded else { return [] }
    insert(request)
    if reportedWait?.sessionId == request.report.sessionId { reportedWait?.hasRequest = true }
    return []
  }

  // claude は、主会話が終わりを待つサブエージェントの確認を、フックが動く前に画面へ出す。
  private func isOnScreen(
    _ request: AgentRequestReport.Request, during run: AgentRun?
  ) -> Bool {
    run?.phase == .waiting && !hasShown && noticeMatch(request) != .different
  }

  private var hasShown: Bool {
    requests.contains { $0.display == .shown && !$0.report.isDetached }
  }

  private func noticeMatch(_ request: AgentRequestReport.Request) -> RequestNotice.Match {
    notice.flatMap(RequestNotice.init)?.match(request) ?? .unknown
  }

  // 利用者の別のフックが先に決めた確認は、画面に出ないまま、待つフックも終わらない。
  private mutating func apply(_ report: SubagentToolEndReport, receivedAt: Date) -> [Ended] {
    let endedAt = AgentReport.time(report.endedAt, receivedAt: receivedAt)
    return remove(.answered, at: endedAt) {
      $0.display != .shown && $0.report.subagentId == report.subagentId && $0.raisedAt <= endedAt
    }
  }

  private mutating func apply(_ report: AgentHookReport, at date: Date) -> [Ended] {
    guard report.followsRun else { return [] }
    let sessionId = report.sessionId
    switch report.state {
    case "waiting":
      // 質問と計画では、待ちの報告が、確認の始まりより先に届く。
      let hasRequest =
        report.messageSource == "notification"
        && (hasJustEnded(in: sessionId, at: date)
          || requests.contains { $0.report.sessionId == sessionId })
      reportedWait = ReportedWait(sessionId: sessionId, since: date, hasRequest: hasRequest)
      return []
    // 1 つのツールについての報告は、一緒に出ているほかの確認の終わりを表さない。
    case "working", "done", AgentHookReport.clearedState:
      guard report.toolName == nil else { return [] }
      let isCleared = report.state == AgentHookReport.clearedState
      return remove(isCleared ? .agentEnded : .answered, at: date) {
        $0.agent == report.agent && $0.report.sessionId == sessionId
          && (isCleared || !$0.report.isSubagent)
      }
    // 前のターンの中断の報告が、次のターンが始まった後に届くことがある。
    default: return []
    }
  }

  private func hasJustEnded(in sessionId: String?, at date: Date) -> Bool {
    guard let endedAt = sessionId.flatMap({ lastEndedAt[$0] }) else { return false }
    return date.timeIntervalSince(endedAt) <= AgentRun.crossingWindow
  }

  private mutating func apply(
    _ status: ProgramStatus, during run: AgentRun?, at date: Date
  ) -> [Ended] {
    // clear は送り主を名乗らない。
    if status.state == .clear { return endNoticed(.agentEnded, at: date) }
    guard let sender = AgentCatalog.profiles.first(where: { $0.programStatus.app == status.app })
    else { return [] }
    let previous = notice
    notice = status.state == .blocked ? status.message ?? "" : nil
    guard sender.programStatus.decides == .hookGaps else { return [] }
    guard status.state == .blocked else {
      // バックグラウンドのサブエージェントが残る間、完了は通知されない。
      return endNoticed(.answered, includingHeld: status.state == .done, at: date)
    }
    let ended = endReplaced(previous, at: date)
    showNoticed(replacing: run?.phase == .waiting && previous != notice)
    return ended
  }

  private mutating func endReplaced(_ previous: String?, at date: Date) -> [Ended] {
    guard let previous = previous.flatMap(RequestNotice.init),
      let next = notice.flatMap(RequestNotice.init), previous != next
    else { return [] }
    let matching = requests.filter {
      $0.endsWithNotice && $0.display == .shown && previous.match($0.report) == .same
    }
    guard matching.count == 1, next.match(matching[0].report) != .same else { return [] }
    return end(matching[0].id, .answered, at: date)
  }

  private mutating func showNoticed(replacing isReplacing: Bool) {
    let unshown = requests.indices.filter { requests[$0].display != .shown }
    let candidate =
      unshown.first { noticeMatch(requests[$0].report) == .same }
      ?? unshown.first {
        !hasShown && (isReplacing || requests[$0].display == .appearing)
          && noticeMatch(requests[$0].report) != .different
      }
    if let candidate { requests[candidate].display = .shown }
  }

  private mutating func endNoticed(
    _ ending: RequestEnding, includingHeld: Bool = true, at date: Date
  ) -> [Ended] {
    notice = nil
    return remove(ending, at: date) {
      $0.endsWithNotice && (includingHeld || $0.display != .held)
    }
  }

  private mutating func remove(
    _ ending: RequestEnding, at date: Date, where isEnding: (RaisedRequest) -> Bool
  ) -> [Ended] {
    let ended = requests.filter(isEnding)
    requests.removeAll(where: isEnding)
    for request in ended { lastEndedAt[request.report.sessionId] = date }
    return ended.map { Ended(id: $0.id, ending: ending) }
  }
}

extension AgentRequestReport.Request {
  // タブの端末で直接動くエージェントのものではない。
  fileprivate var isDetached: Bool { background != nil || isInTmux }
}

// claude が、確認の間に端末へ通知する文言。
private struct RequestNotice: Equatable {
  enum Match { case same, different, unknown }

  private enum Form { case approval, question }

  private let form: Form
  private let text: String

  init?(_ message: String) {
    let message = Self.joiningLines(message)
    if message.hasPrefix("approve ") {
      form = .approval
    } else if message.hasPrefix("answer: ") {
      form = .question
    } else {
      return nil
    }
    text = message
  }

  func match(_ request: AgentRequestReport.Request) -> Match {
    if text == "approve plan" { return request.kind == .plan ? .same : .different }
    guard (form == .question) == (request.kind == .question) else { return .different }
    let shown = request.subject.flatMap(AgentReportText.sanitized)
    guard let subject = shown.map(Self.joiningLines) else { return .unknown }
    switch form {
    case .approval:
      guard let colon = text.range(of: ": ") else { return .unknown }
      return text[colon.upperBound...] == subject ? .same : .different
    case .question: return text.hasPrefix("answer: \(subject) (") ? .same : .different
    }
  }

  private static func joiningLines(_ text: String) -> String {
    text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }
}
