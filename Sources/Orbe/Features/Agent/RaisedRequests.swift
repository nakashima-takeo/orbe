import Foundation
import OrbeTerminalWire

struct RaisedRequest: Equatable {
  let agent: String
  let report: AgentRequestReport.Request
  let raisedAt: Date
  // 終わりを、エージェントの通知で知れる。
  let endsWithNotice: Bool

  init(
    _ report: AgentRequestReport.Request, of agent: String, endsWithNotice: Bool, receivedAt: Date
  ) {
    self.agent = agent
    raisedAt = AgentReport.time(report.raisedAt, receivedAt: receivedAt)
    var report = report
    report.raisedAt = raisedAt
    self.report = report
    self.endsWithNotice = endsWithNotice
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
    // 待ちの間に、最後に始まった確認。終わった後も残す。
    var requestId: String?
  }

  private struct LastEnded: Equatable {
    let id: String
    let at: Date
  }

  private(set) var requests: [RaisedRequest]
  // 今画面に出ている待ちの文言。
  private(set) var notice: String?
  private(set) var reportedWait: ReportedWait?
  private var lastEnded: [String: LastEnded] = [:]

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
    _ report: TerminalReport, during run: AgentRun?, receivedAt: Date
  ) -> [Ended] {
    switch report {
    case .hook(let bytes):
      if let report = AgentHookReport(bytes)?.validated {
        return apply(report, at: AgentReport.time(report.reportedAt, receivedAt: receivedAt))
      }
      if let report = AgentRequestReport(bytes)?.validated {
        raise(report, during: run, receivedAt: receivedAt)
      }
      return []
    case .programStatus(let status, let reportedAt):
      return apply(status.validated, at: AgentReport.time(reportedAt, receivedAt: receivedAt))
    case .commandEnd(let reportedAt):
      return endNoticed(
        .agentEnded, at: AgentReport.time(reportedAt, receivedAt: receivedAt))
    }
  }

  mutating func end(_ id: String, _ ending: RequestEnding, at date: Date) -> [Ended] {
    remove(ending, at: date) { $0.id == id }
  }

  mutating func endAll(_ ending: RequestEnding, at date: Date) -> [Ended] {
    remove(ending, at: date) { _ in true }
  }

  // タブの待ちに対応する確認。
  func awaited(during run: AgentRun?) -> RaisedRequest? {
    guard run?.phase == .waiting else {
      return requests.first { $0.id == reportedWait?.requestId }
    }
    // 背景の会話をタブで開き直すと、その待ちの通知もタブに届く。
    let shown = notice.flatMap(RequestNotice.init)
    return requests.first { !$0.report.isDetached }
      ?? requests.last { shown?.isAbout($0.report) == true }
  }

  // 対応する確認の無い待ちが始まった時刻。
  func uncoveredSince(_ report: AgentReport, during run: AgentRun?) -> Date? {
    if let run, run.phase == .waiting {
      guard awaited(during: run) == nil else { return nil }
      // タブは、その前から、背景の会話の待ちのことがある。
      let startedAt = run.waitStartedAt ?? report.stateChangedAt
      return lastEnded.values.map(\.at).reduce(max(startedAt, report.stateChangedAt), max)
    }
    guard let reportedWait else { return report.stateChangedAt }
    return reportedWait.requestId == nil ? reportedWait.since : nil
  }

  // 端末ホストは、反映の答えを受け取る前に切れると、同じ報告をもう一度渡す。
  private mutating func insert(_ request: RaisedRequest) {
    guard !requests.contains(where: { $0.id == request.id }) else { return }
    requests.append(request)
  }

  private mutating func raise(
    _ report: AgentRequestReport, during run: AgentRun?, receivedAt: Date
  ) {
    let isDetached = report.request.isDetached
    let request = RaisedRequest(
      report.request, of: report.agent, endsWithNotice: !isDetached && run?.phase == .waiting,
      receivedAt: receivedAt)
    let hasEnded =
      switch run?.phase {
      case .working: true
      case .ended: run?.hasEnded(since: request.raisedAt) == true
      case .waiting, nil: false
      }
    guard isDetached || !hasEnded else { return }
    insert(request)
    if reportedWait?.sessionId == request.report.sessionId { reportedWait?.requestId = request.id }
  }

  private mutating func apply(_ report: AgentHookReport, at date: Date) -> [Ended] {
    guard report.followsRun else { return [] }
    let sessionId = report.sessionId
    switch report.state {
    case "waiting":
      // 質問と計画では、待ちの報告が、確認の始まりより先に届く。
      let hasStarted = report.messageSource == "notification"
      reportedWait = ReportedWait(
        sessionId: sessionId, since: date,
        requestId: hasStarted ? latestRequest(in: sessionId, at: date) : nil)
      return []
    // 1 つのツールについての報告は、一緒に出ているほかの確認の終わりを表さない。
    case "working", "done", AgentHookReport.clearedState:
      guard report.toolName == nil else { return [] }
      let ending: RequestEnding =
        report.state == AgentHookReport.clearedState ? .agentEnded : .answered
      return remove(ending, at: date) {
        $0.agent == report.agent && $0.report.sessionId == sessionId
      }
    // 前のターンの中断の報告が、次のターンが始まった後に届くことがある。
    default: return []
    }
  }

  private func latestRequest(in sessionId: String?, at date: Date) -> String? {
    let raised = requests.last { $0.report.sessionId == sessionId }
    guard let ended = sessionId.flatMap({ lastEnded[$0] }),
      date.timeIntervalSince(ended.at) <= AgentRun.crossingWindow,
      raised.map({ $0.raisedAt <= ended.at }) ?? true
    else { return raised?.id }
    return ended.id
  }

  private mutating func apply(_ status: ProgramStatus, at date: Date) -> [Ended] {
    // clear は送り主を名乗らない。
    if status.state == .clear { return endNoticed(.agentEnded, at: date) }
    guard let sender = AgentCatalog.profiles.first(where: { $0.programStatus.app == status.app }),
      sender.programStatus.decides == .hookGaps
    else { return [] }
    guard status.state == .blocked else { return endNoticed(.answered, at: date) }
    let shown = notice.flatMap(RequestNotice.init)
    notice = status.message
    guard let previous = shown, let next = status.message.flatMap(RequestNotice.init),
      previous != next
    else { return [] }
    let matching = requests.filter { $0.endsWithNotice && previous.isAbout($0.report) }
    guard matching.count == 1, !next.isAbout(matching[0].report) else { return [] }
    return end(matching[0].id, .answered, at: date)
  }

  private mutating func endNoticed(_ ending: RequestEnding, at date: Date) -> [Ended] {
    notice = nil
    return remove(ending, at: date) { $0.endsWithNotice }
  }

  private mutating func remove(
    _ ending: RequestEnding, at date: Date, where isEnding: (RaisedRequest) -> Bool
  ) -> [Ended] {
    let ended = requests.filter(isEnding)
    requests.removeAll(where: isEnding)
    for request in ended {
      lastEnded[request.report.sessionId] = LastEnded(id: request.id, at: date)
    }
    return ended.map { Ended(id: $0.id, ending: ending) }
  }
}

extension AgentRequestReport.Request {
  // タブの端末で直接動くエージェントのものではない。
  fileprivate var isDetached: Bool { background != nil || isInTmux }
}

// claude が、確認の間に端末へ通知する文言。
private struct RequestNotice: Equatable {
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

  func isAbout(_ request: AgentRequestReport.Request) -> Bool {
    if text == "approve plan" { return request.kind == .plan }
    let shown = request.subject.flatMap(AgentReportText.sanitized)
    guard let subject = shown.map(Self.joiningLines) else { return false }
    switch form {
    case .approval:
      guard let colon = text.range(of: ": ") else { return false }
      return text[colon.upperBound...] == subject
    case .question: return text.hasPrefix("answer: \(subject) (")
    }
  }

  private static func joiningLines(_ text: String) -> String {
    text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }
}
