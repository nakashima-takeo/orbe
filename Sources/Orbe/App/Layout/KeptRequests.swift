import Foundation
import OrbeSessionLog
import OrbeTerminalWire

// 更新の前の Orbe が預けた値を、更新の後の Orbe が読むので、公開した後は、項目を足すことしかできない。
struct KeptRequests: Codable {
  private enum CodingKeys: String, CodingKey {
    case raised, notice, wait
  }

  private let raised: [WireRaisedRequest]
  private let notice: String?
  private let wait: WireReportedWait?

  init(_ value: RaisedRequests) {
    raised = value.requests.map(WireRaisedRequest.init)
    notice = value.notice
    wait = value.reportedWait.map(WireReportedWait.init)
  }

  init(from decoder: any Decoder) throws {
    let content = try decoder.container(keyedBy: CodingKeys.self)
    raised = content.value(.raised, or: [])
    notice = content.value(.notice, or: nil)
    wait = content.value(.wait, or: nil)
  }

  func value(receivedAt: Date) -> RaisedRequests {
    RaisedRequests(
      requests: raised.compactMap { $0.value(receivedAt: receivedAt) },
      notice: notice.map { AgentReportText.sanitized($0) ?? "" },
      reportedWait: wait?.value(receivedAt: receivedAt))
  }
}

private struct WireRaisedRequest: Codable {
  private enum CodingKeys: String, CodingKey {
    case agent, request, endsWithNotice
  }

  private struct Content {
    let agent: String
    let request: AgentRequestReport.Request
    let endsWithNotice: Bool
  }

  // 読めない要素では nil。
  private let content: Content?

  init(_ value: RaisedRequest) {
    content = Content(
      agent: value.agent, request: value.report, endsWithNotice: value.endsWithNotice)
  }

  init(from decoder: any Decoder) throws {
    guard let content = try? decoder.container(keyedBy: CodingKeys.self),
      let agent = try? content.decode(String.self, forKey: .agent),
      let request = try? content.decode(AgentRequestReport.Request.self, forKey: .request)
    else {
      self.content = nil
      return
    }
    self.content = Content(
      agent: agent, request: request, endsWithNotice: content.value(.endsWithNotice, or: false))
  }

  func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encodeIfPresent(content?.agent, forKey: .agent)
    try container.encodeIfPresent(content?.request, forKey: .request)
    try container.encodeIfPresent(content?.endsWithNotice, forKey: .endsWithNotice)
  }

  func value(receivedAt: Date) -> RaisedRequest? {
    guard let content, AgentSession.isValidCommand(content.agent),
      let request = content.request.validated
    else { return nil }
    return RaisedRequest(
      request, of: content.agent, endsWithNotice: content.endsWithNotice, receivedAt: receivedAt)
  }
}

private struct WireReportedWait: Codable {
  private enum CodingKeys: String, CodingKey {
    case sessionId, since, hasRequest
  }

  private let sessionId: String?
  // 1970 年からの秒。
  private let since: Double?
  private let hasRequest: Bool

  init(_ value: RaisedRequests.ReportedWait) {
    sessionId = value.sessionId
    since = value.since.timeIntervalSince1970
    hasRequest = value.hasRequest
  }

  init(from decoder: any Decoder) throws {
    let content = try decoder.container(keyedBy: CodingKeys.self)
    sessionId = content.value(.sessionId, or: nil)
    since = content.value(.since, or: nil)
    hasRequest = content.value(.hasRequest, or: false)
  }

  func value(receivedAt: Date) -> RaisedRequests.ReportedWait {
    RaisedRequests.ReportedWait(
      sessionId: sessionId.flatMap { AgentSessionId.isSafe($0) ? $0 : nil },
      since: AgentReport.time(
        since.map(Date.init(timeIntervalSince1970:)), receivedAt: receivedAt),
      hasRequest: hasRequest)
  }
}
