import Foundation
import OrbeJobCore
import OrbeRemoteWire
import OrbeTerminalWire

struct OpenRequest {
  enum Owner {
    case tab(Int)
    case job(JobRun)
  }

  enum Source {
    case harness(HarnessInquiry, HarnessHub)
    // 中身は、答えを待つフックがつながっている間だけ持つ。
    case raised(RaisedRequest, ClaudeRequest?)
    case terminal(message: String?, questions: [AgentHookReport.Question])
  }

  enum Choice {
    case cli(HarnessACPPermissionOption)
    case claude(ClaudeChoice)
    case interrupt

    var id: String {
      switch self {
      case .cli(let option): "cli:\(option.optionId)"
      case .claude(let choice): choice.id
      case .interrupt: "interrupt"
      }
    }
  }

  let id: String
  let owner: Owner
  let agent: String
  let raisedAt: Date
  let source: Source
}

extension OpenRequest {
  @MainActor
  init(_ inquiry: HarnessInquiry, in hub: HarnessHub, owner: Owner) {
    let session = hub.sessionById[inquiry.sessionId] ?? hub.rootSession
    self.init(
      id: inquiry.id, owner: owner, agent: session.kind.rawValue, raisedAt: inquiry.raisedAt,
      source: .harness(inquiry, hub))
  }

  init(_ raised: RaisedRequest, hook: ClaudeRequest?, tabId: Int) {
    self.init(
      id: raised.id, owner: .tab(tabId), agent: raised.agent, raisedAt: raised.raisedAt,
      source: .raised(raised, hook))
  }

  init?(terminal tab: WorkspaceTab, localization: LocalizationStore) {
    guard let body = tab.terminalBody, let agent = tab.agentName,
      let status = body.agentStatus, status.state == "waiting"
    else { return nil }
    let since = RemoteTimestamp(status.stateChangedAt).milliseconds
    self.init(
      id: "tab-\(tab.id)-\(since)", owner: .tab(tab.id), agent: agent,
      raisedAt: status.stateChangedAt,
      source: .terminal(
        message: status.shownMessage?.resolve(with: localization),
        questions: body.agentSlot.report?.pendingQuestions ?? []))
  }

  var choices: [Choice] {
    switch source {
    case .harness(let inquiry, let hub):
      let options: [Choice] =
        switch inquiry.kind {
        case .permission(let permission): permission.options.map(Choice.cli)
        case .question: []
        }
      return hub.owner == .tab ? options + [.interrupt] : options
    case .raised(let raised, let request?):
      // 答え終わった確認に遅れて届いた中断は、続いているターンを止める。サブエージェントの確認では、主会話のターンが止まらない。
      let interrupts = raised.endsWithNotice && !raised.report.isSubagent
      return request.choices.map(Choice.claude) + (interrupts ? [.interrupt] : [])
    case .raised(_, nil), .terminal: return []
    }
  }

  var questions: [HarnessUserQuestion]? {
    switch source {
    case .harness(let inquiry, _):
      if case .question(let questions) = inquiry.kind { questions } else { nil }
    case .raised(_, let request): request?.questions
    case .terminal: nil
    }
  }

  var isAnswerable: Bool { questions != nil || !choices.isEmpty }

  var row: RemoteRequest {
    let (tabId, job): (Int?, RemoteRequest.Job?) =
      switch owner {
      case .tab(let id): (id, nil)
      case .job(let run): (nil, RemoteRequest.Job(run))
      }
    return RemoteRequest(
      requestId: id, tabId: tabId, job: job, background: background, agent: agent, kind: kind,
      heading: heading, raisedAt: RemoteTimestamp(raisedAt), answerable: isAnswerable,
      reason: isAnswerable ? nil : RemoteAnswerOutcome.UndeliveredReason.macOnly.rawValue)
  }

  private var background: RemoteRequest.Background? {
    guard case .raised(let raised, _) = source else { return nil }
    return raised.report.background.map { RemoteRequest.Background(cwd: Self.folder($0.cwd)) }
  }

  private var kind: String? {
    switch source {
    case .harness(let inquiry, _): inquiry.isPermission ? "permission" : "question"
    case .raised(let raised, _): raised.report.kind.rawValue
    case .terminal(_, let questions): questions.isEmpty ? nil : "question"
    }
  }
}

extension OpenRequest {
  private static let headingLimit = 200

  var heading: String? {
    let line: String? =
      switch source {
      case .harness(let inquiry, _):
        switch inquiry.kind {
        case .permission(let permission): Self.line(for: permission)
        case .question(let questions):
          Self.line(questions.first?.question) ?? Self.line(questions.first?.header)
        }
      case .raised(let raised, _): raised.report.heading
      case .terminal(let message, let questions):
        Self.line(questions.first?.question) ?? Self.line(message)
      }
    guard let line, !line.isEmpty else { return nil }
    return line.count > Self.headingLimit ? String(line.prefix(Self.headingLimit - 1)) + "…" : line
  }

  private static func line(for permission: HarnessPermissionInquiry) -> String {
    if permission.kind?.lowercased() == "execute" { return permission.titleFirstLine }
    return permission.materials.firstDiff?.path ?? permission.title
  }

  static func folder(_ path: String) -> String {
    HarnessTextSanitizer.sanitizeApprovalIdentifier(
      path, limit: HarnessTextSanitizer.maxToolTitleLimit)
  }

  fileprivate static func line(_ raw: String?) -> String? {
    HarnessTextSanitizer.sanitizeOptionalTitle(raw, limit: HarnessTextSanitizer.maxToolTitleLimit)
  }
}

extension AgentRequestReport.Request {
  var heading: String? {
    guard kind == .permission else {
      return OpenRequest.line(headingText) ?? OpenRequest.line(toolName)
    }
    return HarnessTextSanitizer.sanitizeOptionalApprovalSingleLine(
      headingText, limit: HarnessTextSanitizer.maxToolTitleLimit)
  }
}

extension RemoteRequest.Job {
  fileprivate init(_ run: JobRun) {
    self.init(
      workspaceId: run.workspace, jobId: run.definition.id, name: run.definition.displayName,
      runId: run.id)
  }
}
