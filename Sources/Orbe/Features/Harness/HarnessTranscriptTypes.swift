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
}

struct HarnessDelivery: Codable, Equatable, Sendable {
  let kind: HarnessDeliveryKind
  let summary: String
  let shown: String
  let text: String
  /// 本文の先頭の `/` を、CLI のコマンドとして解釈させない。
  var escapesCommands = false

  private enum CodingKeys: String, CodingKey { case kind, summary, shown, text }
}

/// `delivered` エントリに記録する配信要約（プロンプト本文 `text` は除外する）。
struct HarnessDeliveredItem: Codable, Equatable, Sendable {
  let kind: HarnessDeliveryKind
  let summary: String
  let shown: String

  init(kind: HarnessDeliveryKind, summary: String, shown: String) {
    self.kind = kind
    self.summary = summary
    self.shown = shown
  }

  init(from delivery: HarnessDelivery) {
    self.kind = delivery.kind
    self.summary = delivery.summary
    self.shown = delivery.shown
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

/// 接続時に送信しなかった外部 MCP サーバー。サーバー名と理由だけを持ち、環境変数・ヘッダー・URL は持たない。
struct HarnessExcludedMCPServer: Codable, Equatable, Sendable {
  enum Reason: String, Codable, Equatable, Sendable {
    /// 裸コマンドを子プロセスの実行環境の `PATH` で解決できない。
    case commandNotFound = "command-not-found"
    /// アダプタが `mcpCapabilities.http` を広告しない。
    case httpUnsupported = "http-unsupported"
  }

  let name: String
  let reason: Reason

  /// 接続準備時の除外とハンドシェイク時の HTTP 除外を、サーバー名の生 UTF-8 昇順にまとめる。
  static func merged(_ prepared: [Self], httpUnsupported: [String]) -> [Self] {
    (prepared + httpUnsupported.map { Self(name: $0, reason: .httpUnsupported) })
      .sorted { $0.name.utf8.lexicographicallyPrecedes($1.name.utf8) }
  }
}

struct HarnessConnectedEntry: Equatable, Sendable {
  let resumed: Bool
  let agent: String
  let version: String
  let role: String?
  let roleSource: HarnessRoleSource?
  let systemPromptDelivery: HarnessSystemPromptDelivery
  let tools: [String]
  let model: String?
  /// サーバー名の生 UTF-8 昇順。
  var excludedMCPServers: [HarnessExcludedMCPServer] = []
}

/// `role` と `roleSource` は両方あるか両方無い（役割なしの子）。
struct HarnessAgentStartedEntry: Equatable, Sendable {
  let child: String
  let childKind: HarnessAgentKind
  let role: String?
  let roleSource: HarnessRoleSource?
  let skill: String?
  let group: String?
  let model: String?
  let assigned: Bool
  /// 明示指定の CLI・モデルで起動した（自動で引き継がない）。
  var autoFallbackDisabled = false
}

enum HarnessToolRejectReason: String, Codable, Equatable, Sendable {
  case interrupted
  case skillUnavailable = "skill-unavailable"
  case roleUnavailable = "role-unavailable"
  case fallbackExhausted = "fallback-exhausted"
}

extension HarnessToolRejectReason {
  /// 過去の会話記録にある `role-skill-unavailable` は `skillUnavailable` として読む。
  init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    let raw = try container.decode(String.self)
    if raw == "role-skill-unavailable" {
      self = .skillUnavailable
      return
    }
    guard let reason = Self(rawValue: raw) else {
      throw DecodingError.dataCorruptedError(
        in: container, debugDescription: "unknown tool reject reason: \(raw)")
    }
    self = reason
  }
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
  /// 自動引き継ぎで切り替えたときの契機（手動は `nil`）。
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
  let durationMs: Int?

  /// エンジンからの通常生成用（実行 CLI と所要時間は必ず確定する）。
  init(kind: HarnessAgentKind, model: String?, durationMs: Int) {
    self.kind = kind
    self.model = model
    self.durationMs = max(0, durationMs)
  }

  /// 部分欠落 JSON の後方互換デコード用。3 項目すべて `nil` の場合は `nil` を返し空メタを作らない。
  init?(kind: HarnessAgentKind?, model: String?, durationMs: Int?) {
    guard kind != nil || model != nil || durationMs != nil else { return nil }
    self.kind = kind
    self.model = model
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
  /// `fallbackExhausted` は配信済みターンが全候補枯渇で即停止したときの試行結果。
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

/// 追記専用の確定トランスクリプトエントリ（25 種）。`entryType` は DB の `entry_type` 列と一致する。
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
  case agentResumed(child: String, childKind: HarnessAgentKind, group: String?)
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
      // 回復待ちから再開した発話を待機前の発話と分ける（未配信の即停止では直前の完了発言を残す）。
      entry.mode == .waitingRecovery
    default:
      false
    }
  }
}

/// 確定前の進行中エントリ（実行中ツール + 進行中発話）。
enum HarnessPendingEntry: Equatable, Sendable {
  case tool(HarnessToolEntry)
  case message(text: String)
  case thought(text: String)
}

/// セッション状態（保持せず都度導出する 11 値）。
enum HarnessSessionState: String, Equatable, Sendable {
  case connecting
  case working
  /// 優先順の全候補が使えず、利用枠の回復を待っている。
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
