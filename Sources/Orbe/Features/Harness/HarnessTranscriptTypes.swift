import Foundation

enum HarnessDeliveryKind: String, Codable, Equatable, Sendable {
  case human
  case skill
  case childDone
  case childFailed
  case childQuestion
  case fromParent
  case userAnswer
  case notice

  var isUserUtterance: Bool { self == .human || self == .skill }
}

struct HarnessDelivery: Codable, Equatable, Sendable {
  let kind: HarnessDeliveryKind
  let summary: String
  let shown: String
  let text: String
  var escapesCommands = false
  var plugin: HarnessPluginContext?

  private enum CodingKeys: String, CodingKey { case kind, summary, shown, text }
}

struct HarnessDeliveredItem: Codable, Equatable, Sendable {
  let kind: HarnessDeliveryKind
  let summary: String
  let shown: String
  let text: String?

  init(kind: HarnessDeliveryKind, summary: String, shown: String, text: String? = nil) {
    self.kind = kind
    self.summary = summary
    self.shown = shown
    self.text = text
  }

  init(from delivery: HarnessDelivery) {
    self.kind = delivery.kind
    self.summary = delivery.summary
    self.shown = delivery.shown
    self.text = delivery.kind.isUserUtterance ? nil : delivery.text
  }
}

enum HarnessCancelCause: String, Codable, Equatable, Sendable {
  case interrupt
  case exit
}

enum HarnessWait: Hashable, Equatable, Sendable {
  case child(String)
  case parent
  case user(String)
}

enum HarnessToolEntryStatus: String, Codable, Equatable, Sendable {
  case pending
  case inProgress = "in_progress"
  case completed
  case failed
  case unknown

  init(acpStatus: HarnessACPToolStatus) {
    switch acpStatus {
    case .pending: self = .pending
    case .inProgress: self = .inProgress
    case .completed: self = .completed
    case .failed: self = .failed
    case .unknown: self = .unknown
    }
  }
}

struct HarnessToolEntry: Equatable, Sendable {
  let id: String
  var title: String
  var kind: String?
  var status: HarnessToolEntryStatus
  var content: [HarnessACPToolContent]
  var output: String

  var displayVerb: String {
    Self.displayVerb(kind: kind, hasDiff: content.contains(where: Self.isDiffContent))
  }

  var displaySummary: String {
    var diffPaths: [String] = []
    for piece in content {
      if case .diff(let path, _, _) = piece {
        diffPaths.append(
          HarnessTextSanitizer.sanitizeTitle(path, limit: HarnessTextSanitizer.maxToolTitleLimit))
        if diffPaths.count >= 2 { break }
      }
    }
    let safeTitle = HarnessTextSanitizer.sanitizeTitle(
      title, limit: HarnessTextSanitizer.maxToolTitleLimit)
    return Self.formatDisplaySummary(title: safeTitle, diffPaths: diffPaths)
  }

  var liveDetail: HarnessLiveToolDetail {
    HarnessLiveToolDetail(verb: displayVerb, summary: displaySummary)
  }

  static func displayVerb(kind: String?, hasDiff: Bool) -> String {
    switch kind?.lowercased() {
    case "edit": "Edit"
    case "read": "Read"
    case "execute": "Bash"
    case "search": "Search"
    case "fetch": "Fetch"
    default: hasDiff ? "Edit" : "Tool"
    }
  }

  static func formatDisplaySummary(title: String, diffPaths: [String]) -> String {
    if diffPaths.count == 1 {
      let path = diffPaths[0]
      if title.isEmpty || path == title || path.hasSuffix("/\(title)") { return path }
      if !title.contains(path) {
        return HarnessTextSanitizer.sanitizeTitle(
          "\(title)  \(path)", limit: HarnessTextSanitizer.maxToolTitleLimit)
      }
    }
    return title
  }

  private static func isDiffContent(_ piece: HarnessACPToolContent) -> Bool {
    if case .diff = piece { return true }
    return false
  }
}

struct HarnessExcludedMCPServer: Codable, Equatable, Sendable {
  enum Reason: String, Codable, Equatable, Sendable {
    case commandNotFound = "command-not-found"
    case httpUnsupported = "http-unsupported"
  }

  let name: String
  let reason: Reason

  static func merged(_ prepared: [Self], httpUnsupported: [String]) -> [Self] {
    (prepared + httpUnsupported.map { Self(name: $0, reason: .httpUnsupported) })
      .sorted { $0.name.utf8.lexicographicallyPrecedes($1.name.utf8) }
  }
}

struct HarnessConnectedEntry: Equatable, Sendable {
  let resumed: Bool
  let acpAgent: String
  let version: String
  let agent: String?
  let agentSource: HarnessExtensionSource?
  let systemPromptDelivery: HarnessSystemPromptDelivery
  let tools: [String]
  let model: String?
  var excludedMCPServers: [HarnessExcludedMCPServer] = []
}

struct HarnessAgentStartedEntry: Equatable, Sendable {
  let child: String
  let childKind: HarnessAgentKind
  let agent: String?
  let agentSource: HarnessExtensionSource?
  let skill: String?
  let group: String?
  let model: String?
  let assigned: Bool
  var explicitlySpecified = false
  var autoFallbackDisabled = false
}

enum HarnessToolRejectReason: String, Codable, Equatable, Sendable {
  case interrupted
  case skillUnavailable = "skill-unavailable"
  case agentUnavailable = "agent-unavailable"
  case fallbackExhausted = "fallback-exhausted"
}

enum HarnessGroupWaitingFor: Equatable, Sendable {
  case turnEnd
  case sessions([String])
}

enum HarnessModelEventResult: String, Codable, Equatable, Sendable {
  case switched
  case rejected
  case listed
  case fallback
}

struct HarnessModelEntry: Equatable, Sendable {
  let result: HarnessModelEventResult
  let requested: String?
  let current: String?
  let options: [HarnessACPSelectOption]
  let error: String?
  var trigger: HarnessHandoffTrigger?
}

enum HarnessApprovalPolicyEventResult: String, Codable, Equatable, Sendable {
  case switched
  case fallback
  case rejected
}

struct HarnessApprovalPolicyEntry: Equatable, Sendable {
  let result: HarnessApprovalPolicyEventResult
  let policy: HarnessApprovalPolicy
  let requestedMode: String?
  let appliedMode: String?
  let error: String?
  let appliesOnNextTurn: Bool

  init(
    result: HarnessApprovalPolicyEventResult,
    policy: HarnessApprovalPolicy,
    requestedMode: String?,
    appliedMode: String?,
    error: String?,
    appliesOnNextTurn: Bool = false
  ) {
    self.result = result
    self.policy = policy
    self.requestedMode = requestedMode
    self.appliedMode = appliedMode
    self.error = error
    self.appliesOnNextTurn = appliesOnNextTurn
  }
}

struct HarnessTurnMeta: Equatable, Sendable {
  let kind: HarnessAgentKind?
  let model: String?
  let effort: String?
  let durationMs: Int?

  init(kind: HarnessAgentKind, model: String?, effort: String? = nil, durationMs: Int) {
    self.kind = kind
    self.model = model
    self.effort = effort
    self.durationMs = max(0, durationMs)
  }

  init?(kind: HarnessAgentKind?, model: String?, effort: String? = nil, durationMs: Int?) {
    guard kind != nil || model != nil || durationMs != nil else { return nil }
    self.kind = kind
    self.model = model
    self.effort = effort
    self.durationMs = durationMs
  }
}

enum HarnessTurnOutcome: Equatable, Sendable {
  case completed(
    waits: [HarnessWait],
    reportedTo: String?,
    held: Bool,
    meta: HarnessTurnMeta? = nil
  )
  case cancelled(cause: HarnessCancelCause)
  case failed(
    reason: String,
    waits: [HarnessWait],
    fallbackExhausted: HarnessFallbackExhaustedDetail? = nil
  )
}

enum HarnessBoundary: Equatable, Sendable {
  case outcome(HarnessTurnOutcome)
  case cancelled(cause: HarnessCancelCause, waits: [HarnessWait])
}

enum HarnessEntry: Equatable, Sendable {
  case message(text: String)
  case thought(text: String)
  case tool(HarnessToolEntry)
  case toolContent(id: String, title: String, content: [HarnessACPToolContent])
  case connected(HarnessConnectedEntry)
  case released(exited: Bool)
  case delivered(items: [HarnessDeliveredItem])
  case undelivered(items: [HarnessDelivery])
  case skillAccepted(skill: String, args: String?)
  case agentStarted(HarnessAgentStartedEntry)
  case agentResumed(
    child: String, childKind: HarnessAgentKind, group: String?, childEntryCount: Int? = nil)
  case askParentAccepted(question: String)
  case askUserAccepted(question: String, questions: [HarnessUserQuestion])
  case userAnswered(question: String, answers: [String])
  case toolRejected(tool: String, error: String, reason: HarnessToolRejectReason?)
  case autoApproved(title: String)
  case groupHeld(group: String, waitingFor: HarnessGroupWaitingFor)
  case groupDelivered(group: String, children: [String])
  case model(HarnessModelEntry)
  case approvalPolicy(HarnessApprovalPolicyEntry)
  case parentHandoff(HarnessParentHandoffEntry)
  case fallbackExhausted(HarnessFallbackExhaustedEntry)
  case deadlock(waitingChildren: [String])
  case outcome(HarnessTurnOutcome)
  case cancelled(cause: HarnessCancelCause, waits: [HarnessWait])
  case contextPosition(HarnessContextPosition)
  case rewound(HarnessContextPosition)

  var entryType: String {
    switch self {
    case .message: "message"
    case .thought: "thought"
    case .tool: "tool"
    case .toolContent: "tool-content"
    case .connected: "connected"
    case .released: "released"
    case .delivered: "delivered"
    case .undelivered: "undelivered"
    case .skillAccepted: "skill-accepted"
    case .agentStarted: "agent-started"
    case .agentResumed: "agent-resumed"
    case .askParentAccepted: "ask-parent-accepted"
    case .askUserAccepted: "ask-user-accepted"
    case .userAnswered: "user-answered"
    case .toolRejected: "tool-rejected"
    case .autoApproved: "auto-approved"
    case .groupHeld: "group-held"
    case .groupDelivered: "group-delivered"
    case .model: "model"
    case .approvalPolicy: "approval-policy"
    case .parentHandoff: "parent-handoff"
    case .fallbackExhausted: "fallback-exhausted"
    case .deadlock: "deadlock"
    case .outcome: "outcome"
    case .cancelled: "cancelled"
    case .contextPosition: "context-position"
    case .rewound: "rewound"
    }
  }

  var flushesActiveSpeech: Bool {
    switch self {
    case .toolContent, .autoApproved, .approvalPolicy, .userAnswered, .groupHeld, .groupDelivered,
      .contextPosition, .rewound:
      false
    case .model(let entry):
      switch entry.result {
      case .switched, .fallback:
        true
      case .listed, .rejected:
        false
      }
    case .skillAccepted, .agentStarted, .agentResumed, .askParentAccepted, .askUserAccepted,
      .toolRejected, .parentHandoff, .fallbackExhausted, .message, .thought, .tool, .connected,
      .released, .delivered, .undelivered, .deadlock, .outcome, .cancelled:
      true
    }
  }

  var advancesToolEpoch: Bool {
    switch self {
    case .skillAccepted, .agentStarted, .agentResumed, .askParentAccepted, .askUserAccepted,
      .toolRejected, .parentHandoff:
      true
    case .model(let entry):
      entry.result == .switched
    case .fallbackExhausted(let entry):
      entry.mode == .waitingRecovery
    default:
      false
    }
  }
}

enum HarnessPendingEntry: Equatable, Sendable {
  case tool(HarnessToolEntry)
  case message(text: String)
  case thought(text: String)
}

enum HarnessSessionState: String, Equatable, Sendable {
  case connecting
  case working
  case waitingRecovery
  case permission
  case waitingUser
  case waitingParent
  case waitingChild
  case done
  case cancelled
  case failed
  case idle
}
