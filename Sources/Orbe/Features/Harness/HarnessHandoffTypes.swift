import Foundation

enum HarnessHandoffModelSelection: Equatable, Sendable {
  case explicit(String)
  case cliDefault
}

enum HarnessParentHandoffBlocker: Equatable, Sendable {
  case closing
  case switching
  case effortChanging
  case approvalPolicySwitching
  case notReady
  case turnActive
  case pendingInquiries
  case activeChildrenOrWaits

  init(_ blocker: HarnessModelSwitchBlocker) {
    switch blocker {
    case .closing: self = .closing
    case .switching: self = .switching
    case .effortChanging: self = .effortChanging
    case .approvalPolicySwitching: self = .approvalPolicySwitching
    case .notReady: self = .notReady
    case .turnActive: self = .turnActive
    }
  }

  var message: String {
    switch self {
    case .closing: "会話は終了しています。"
    case .switching: "モデル切替または親 CLI の切り替えを実行中のため切り替えられません。"
    case .effortChanging: "effort の変更を実行中のため親 CLI を切り替えられません。"
    case .approvalPolicySwitching: "承認ポリシーの切替を実行中のため親 CLI を切り替えられません。"
    case .notReady: "親セッションが接続完了状態ではないため親 CLI を切り替えられません。"
    case .turnActive: "親セッションのターン進行中または開始待ち中は親 CLI を切り替えられません。"
    case .pendingInquiries: "未回答の問い合わせがあるため親 CLI を切り替えられません。"
    case .activeChildrenOrWaits: "稼働中・待ち中の子セッションまたは未配信の報告があるため親 CLI を切り替えられません。"
    }
  }
}

enum HarnessParentHandoffResult: Equatable, Sendable {
  case switched(kind: HarnessAgentKind, model: String?)
  case rejected(String)
}

struct HarnessHandoffChangedFile: Codable, Equatable, Sendable {
  let path: String
  let addedLines: Int?
  let removedLines: Int?
}

struct HarnessHandoffResumableChild: Codable, Equatable, Sendable {
  let id: String
  let agent: String?
  let kind: HarnessAgentKind
  let model: String?
}

enum HarnessHandoffTrigger: String, Codable, Equatable, Sendable {
  case manual
  case quotaExhausted
  case thresholdReached
  case poolReserved
  case adapterUnavailable
}

struct HarnessHandoffReasonMeta: Equatable, Sendable {
  let poolLabel: String?
  let thresholdPercent: Int?
  let resetAtMs: Int64?
  let recoveredFromWait: Bool
  let candidateRank: Int?
}

struct HarnessParentHandoffEntry: Equatable, Sendable {
  let fromKind: HarnessAgentKind
  let fromModel: String?
  let toKind: HarnessAgentKind
  let toModel: String?
  let recentTurnCount: Int
  let changedFiles: [HarnessHandoffChangedFile]
  let totalChangedFileCount: Int
  let resumableChildren: [HarnessHandoffResumableChild]
  let totalResumableChildCount: Int
  var trigger: HarnessHandoffTrigger = .manual
  var reasonPoolLabel: String?
  var reasonThresholdPercent: Int?
  var reasonResetAtMs: Int64?
  var recoveredFromWait = false
  var candidateRank: Int?
  var excludedMCPServers: [HarnessExcludedMCPServer] = []

  var reasonResetAt: Date? { reasonResetAtMs.map(Date.init(millisSince1970:)) }
}

extension HarnessParentHandoffEntry {
  static func decode(
    from c: KeyedDecodingContainer<HarnessEntry.EntryCodingKeys>
  ) throws -> HarnessParentHandoffEntry {
    let entry = HarnessParentHandoffEntry(
      fromKind: try c.decode(HarnessAgentKind.self, forKey: .fromKind),
      fromModel: try c.decodeIfPresent(String.self, forKey: .fromModel),
      toKind: try c.decode(HarnessAgentKind.self, forKey: .toKind),
      toModel: try c.decodeIfPresent(String.self, forKey: .toModel),
      recentTurnCount: try c.decode(Int.self, forKey: .recentTurnCount),
      changedFiles: try c.decode([HarnessHandoffChangedFile].self, forKey: .changedFiles),
      totalChangedFileCount: try c.decode(Int.self, forKey: .totalChangedFileCount),
      resumableChildren: try c.decode(
        [HarnessHandoffResumableChild].self, forKey: .resumableChildren),
      totalResumableChildCount: try c.decode(Int.self, forKey: .totalResumableChildCount),
      trigger: try c.decodeIfPresent(HarnessHandoffTrigger.self, forKey: .trigger) ?? .manual,
      reasonPoolLabel: try c.decodeIfPresent(String.self, forKey: .reasonPoolLabel),
      reasonThresholdPercent: try c.decodeIfPresent(Int.self, forKey: .reasonThresholdPercent),
      reasonResetAtMs: try c.decodeIfPresent(Int64.self, forKey: .reasonResetAtMs),
      recoveredFromWait: try c.decodeIfPresent(Bool.self, forKey: .recoveredFromWait) ?? false,
      candidateRank: try c.decodeIfPresent(Int.self, forKey: .candidateRank),
      excludedMCPServers: try c.decodeIfPresent(
        [HarnessExcludedMCPServer].self, forKey: .excludedMCPServers) ?? []
    )
    guard entry.isConsistent else {
      throw DecodingError.dataCorruptedError(
        forKey: .type, in: c, debugDescription: "inconsistent parent-handoff entry")
    }
    return entry
  }

  func encode(to c: inout KeyedEncodingContainer<HarnessEntry.EntryCodingKeys>) throws {
    try c.encode(fromKind, forKey: .fromKind)
    try c.encodeIfPresent(fromModel, forKey: .fromModel)
    try c.encode(toKind, forKey: .toKind)
    try c.encodeIfPresent(toModel, forKey: .toModel)
    try c.encode(recentTurnCount, forKey: .recentTurnCount)
    try c.encode(changedFiles, forKey: .changedFiles)
    try c.encode(totalChangedFileCount, forKey: .totalChangedFileCount)
    try c.encode(resumableChildren, forKey: .resumableChildren)
    try c.encode(totalResumableChildCount, forKey: .totalResumableChildCount)
    if trigger != .manual { try c.encode(trigger, forKey: .trigger) }
    try c.encodeIfPresent(reasonPoolLabel, forKey: .reasonPoolLabel)
    try c.encodeIfPresent(reasonThresholdPercent, forKey: .reasonThresholdPercent)
    try c.encodeIfPresent(reasonResetAtMs, forKey: .reasonResetAtMs)
    if recoveredFromWait { try c.encode(true, forKey: .recoveredFromWait) }
    try c.encodeIfPresent(candidateRank, forKey: .candidateRank)
    if !excludedMCPServers.isEmpty { try c.encode(excludedMCPServers, forKey: .excludedMCPServers) }
  }

  var isConsistent: Bool {
    recentTurnCount >= 0
      && totalChangedFileCount >= changedFiles.count
      && totalResumableChildCount >= resumableChildren.count
      && changedFiles.allSatisfy { file in
        !file.path.isEmpty && (file.addedLines ?? 0) >= 0 && (file.removedLines ?? 0) >= 0
      }
      && resumableChildren.allSatisfy { !$0.id.isEmpty && $0.agent?.isEmpty != true }
      && reasonThresholdPercent.map { (1...100).contains($0) } ?? true
      && candidateRank.map { $0 >= 1 } ?? true
      && reasonPoolLabel?.isEmpty != true
      && reasonResetAtMs.map { $0 >= 0 } ?? true
      && excludedMCPServers.allSatisfy { !$0.name.isEmpty }
  }

  func withReason(trigger: HarnessHandoffTrigger, meta: HarnessHandoffReasonMeta?) -> Self {
    var copy = self
    copy.trigger = trigger
    copy.reasonPoolLabel = meta?.poolLabel
    copy.reasonThresholdPercent = meta?.thresholdPercent
    copy.reasonResetAtMs = meta?.resetAtMs
    copy.recoveredFromWait = meta?.recoveredFromWait ?? false
    copy.candidateRank = meta?.candidateRank
    return copy
  }
}
