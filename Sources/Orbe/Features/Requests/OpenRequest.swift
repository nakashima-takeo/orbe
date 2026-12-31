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
    case terminal(message: String?, questions: [AgentHookReport.Question])
  }

  enum Choice {
    case cli(HarnessACPPermissionOption)
    case interrupt

    var id: String {
      switch self {
      case .cli(let option): "cli:\(option.optionId)"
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
    guard case .harness(let inquiry, let hub) = source else { return [] }
    let options: [Choice] =
      switch inquiry.kind {
      case .permission(let permission): permission.options.map(Choice.cli)
      case .question: []
      }
    return hub.owner == .tab ? options + [.interrupt] : options
  }

  var isAnswerable: Bool {
    guard case .harness(let inquiry, _) = source else { return false }
    return inquiry.isQuestion || !choices.isEmpty
  }

  var row: RemoteRequest {
    let (tabId, job): (Int?, RemoteRequest.Job?) =
      switch owner {
      case .tab(let id): (id, nil)
      case .job(let run): (nil, RemoteRequest.Job(run))
      }
    return RemoteRequest(
      requestId: id, tabId: tabId, job: job, agent: agent, kind: kind, heading: heading,
      raisedAt: RemoteTimestamp(raisedAt), answerable: isAnswerable,
      reason: isAnswerable ? nil : RemoteAnswerOutcome.UndeliveredReason.macOnly.rawValue)
  }

  private var kind: String? {
    switch source {
    case .harness(let inquiry, _): inquiry.isPermission ? "permission" : "question"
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

  private static func line(_ raw: String?) -> String? {
    HarnessTextSanitizer.sanitizeOptionalTitle(raw, limit: HarnessTextSanitizer.maxToolTitleLimit)
  }
}

extension RemoteRequest.Job {
  fileprivate init(_ run: JobRun) {
    self.init(
      workspaceId: run.workspace, jobId: run.definition.id, name: run.definition.displayName,
      runId: run.id)
  }
}
