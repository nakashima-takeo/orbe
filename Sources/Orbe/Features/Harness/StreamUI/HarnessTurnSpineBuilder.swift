import Foundation

/// 確定ターンメタ・表示列・ライブ状態・配下の問い合わせから発言ジャンプバーのターン一覧を単一経路で組む純関数群。
enum HarnessTurnSpineBuilder {
  /// 表示中セッションのライブ状態。
  struct LiveContext {
    let isLive: Bool
    let sessionId: String
    let sessions: [HarnessStreamSessionSummary]
    let inquiries: [HarnessInquiry]
    /// 進行中出力（実行中ツール・進行中回答）があるか。
    let hasPendingItems: Bool
  }

  /// 表示列から集計するターン単位の作業統計。
  struct TurnStats: Equatable {
    var workStepCount = 0
    var diffAdded = 0
    var diffRemoved = 0
    var failedStepCount = 0
    var hasRunningWorkGroup = false
    var structuralLogCount = 0
    var assistantBlockCount = 0

    var totalDiffStats: HarnessDiffStats? {
      diffAdded > 0 || diffRemoved > 0
        ? HarnessDiffStats(added: diffAdded, removed: diffRemoved) : nil
    }
  }

  static func build(
    records: [HarnessStreamEntryMapper.CommittedTurnRecord],
    displayedItems: [HarnessStreamItem],
    live: LiveContext
  ) -> [HarnessTurnSpineItem] {
    guard !records.isEmpty else { return [] }
    let stats = collectStats(displayedItems, turnCount: records.count)
    let current = live.sessions.first { $0.id == live.sessionId }
    let lastIndex = records.count - 1
    return records.map { record in
      let turnStats = stats[record.turnIndex]
      let isOpenLastTurn = record.turnIndex == lastIndex && record.terminalState == .none
      return HarnessTurnSpineItem(
        id: record.anchorId,
        turnIndex: record.turnIndex,
        promptExcerpt: record.promptExcerpt,
        precededByHandoff: record.precededByHandoff,
        modelPair: modelPair(record: record, isOpenLastTurn: isOpenLastTurn, current: current),
        status: status(
          record: record, stats: turnStats, isLastTurn: record.turnIndex == lastIndex,
          current: current, live: live),
        workStepCount: turnStats.workStepCount,
        totalDiffStats: turnStats.totalDiffStats,
        failedStepCount: turnStats.failedStepCount,
        durationMs: record.completionMeta?.durationMs,
        weight: weight(turnStats)
      )
    }
  }

  static func collectStats(_ items: [HarnessStreamItem], turnCount: Int) -> [TurnStats] {
    var stats = Array(repeating: TurnStats(), count: turnCount)
    for item in items {
      guard let turn = item.turnIndex, stats.indices.contains(turn) else { continue }
      switch item.kind {
      case .workGroup(let group):
        stats[turn].workStepCount += group.workStepCount
        stats[turn].diffAdded += group.totalDiffStats?.added ?? 0
        stats[turn].diffRemoved += group.totalDiffStats?.removed ?? 0
        stats[turn].failedStepCount += group.failedCount
        stats[turn].hasRunningWorkGroup = stats[turn].hasRunningWorkGroup || group.isRunning
      case .log:
        stats[turn].structuralLogCount += 1
      case .assistantMessage(let blocks):
        stats[turn].assistantBlockCount += blocks.reduce(0) { $0 + weightBlockCount($1) }
      case .userTurn, .turnMeta, .parentHandoff:
        break
      }
    }
    return stats
  }

  /// 発言ジャンプバーのターン重み集計用ブロック数（リスト・引用の内部を再帰合算する）。
  private static func weightBlockCount(_ block: HarnessMarkdownBlock) -> Int {
    switch block {
    case .heading, .paragraph, .codeBlock, .table, .thematicBreak:
      return 1
    case .blockQuote(let blocks):
      return max(1, blocks.reduce(0) { $0 + weightBlockCount($1) })
    case .list(let list):
      return max(
        1,
        list.items.reduce(0) { total, item in
          total + max(1, item.blocks.reduce(0) { $0 + weightBlockCount($1) })
        })
    }
  }

  /// 離散ターン重み。ストリーミング中の 1 文字変化では揺れない段階値だけで決める。
  static func weight(_ stats: TurnStats) -> Double {
    let stepScore = min(1.2, Double(stats.workStepCount) * 0.25)
    let structuralScore = min(0.4, Double(stats.structuralLogCount) * 0.15)
    let proseScore: Double =
      switch stats.assistantBlockCount {
      case 0: 0
      case 1...2: 0.2
      case 3...6: 0.5
      default: 0.8
      }
    let diffBonus = stats.totalDiffStats == nil ? 0 : 0.2
    return min(2.8, max(1.0, 1.0 + stepScore + structuralScore + proseScore + diffBonus))
  }

  private static func modelPair(
    record: HarnessStreamEntryMapper.CommittedTurnRecord,
    isOpenLastTurn: Bool,
    current: HarnessStreamSessionSummary?
  ) -> HarnessModelPairParts? {
    let kind: HarnessAgentKind?
    let model: String?
    if let meta = record.completionMeta {
      kind = meta.kind ?? record.inferredKind ?? current?.kind
      model = meta.model ?? record.inferredModel
    } else if isOpenLastTurn {
      kind = current?.kind ?? record.inferredKind
      model = current?.model ?? record.inferredModel
    } else {
      kind = record.inferredKind ?? current?.kind
      model = record.inferredModel
    }
    return kind.map { .modelPair(kind: $0, model: model) }
  }

  private static func status(
    record: HarnessStreamEntryMapper.CommittedTurnRecord,
    stats: TurnStats,
    isLastTurn: Bool,
    current: HarnessStreamSessionSummary?,
    live: LiveContext
  ) -> HarnessTurnSpineItem.Status {
    if live.isLive, isLastTurn,
      let liveStatus = liveStatus(
        record: record, stats: stats, current: current, live: live)
    {
      return liveStatus
    }
    switch record.terminalState {
    case .failed: return .failed
    case .cancelled: return .cancelled
    case .none, .completed: return .normal
    }
  }

  /// ライブ中の最終ターンの確認待ち・稼働中判定（既存の `isWaitingInput` / `isWorkingState` 2 軸に揃える）。
  private static func liveStatus(
    record: HarnessStreamEntryMapper.CommittedTurnRecord,
    stats: TurnStats,
    current: HarnessStreamSessionSummary?,
    live: LiveContext
  ) -> HarnessTurnSpineItem.Status? {
    let state = current?.state ?? .idle
    let scoped = scopedInquiryCount(live: live)
    let isWaiting =
      state.isWaitingInput
      || (scoped > 0
        && (record.terminalState == .none || state.isWorkingState || state.isWaitingInput))
    if isWaiting { return .waiting(count: max(1, scoped)) }
    let isRunning =
      stats.hasRunningWorkGroup || live.hasPendingItems || state == .working
      || state == .waitingChild || state == .waitingParent || state == .waitingRecovery
      || (state == .connecting && record.terminalState == .none)
    guard isRunning else { return nil }
    switch state {
    case .waitingParent: return .running(.waitingParent)
    case .waitingRecovery: return .running(.waitingRecovery)
    case .waitingChild: return .running(.waitingChild)
    default: return .running(.running)
    }
  }

  /// 表示中セッション自身と、その子孫セッションに属する問い合わせの件数。
  private static func scopedInquiryCount(live: LiveContext) -> Int {
    guard !live.inquiries.isEmpty else { return 0 }
    let parentById = Dictionary(
      live.sessions.map { ($0.id, $0.parentId) }, uniquingKeysWith: { first, _ in first })
    return live.inquiries.filter { inquiry in
      var cursor: String? = inquiry.sessionId
      var visited: Set<String> = []
      while let id = cursor, visited.insert(id).inserted {
        if id == live.sessionId { return true }
        cursor = parentById[id] ?? nil
      }
      return false
    }.count
  }

  /// 現在ターンの解決。ジャンプ直後 → 実測下端到達 → 最上可視ターン → 未計測時のフォールバックの順。
  /// `topVisibleTurnIndex` は最上可視アイテムのターン番号（最初の発言より前は 0、可視アイテムなしは nil）。
  static func resolveActiveTurnIndex(
    turnCount: Int,
    lastJumpedTurnIndex: Int?,
    isNearBottom: Bool?,
    topVisibleTurnIndex: Int?,
    fallbackToBottom: Bool
  ) -> Int? {
    guard turnCount > 0 else { return nil }
    if let jumped = lastJumpedTurnIndex, (0..<turnCount).contains(jumped) { return jumped }
    if isNearBottom == true { return turnCount - 1 }
    if let top = topVisibleTurnIndex { return min(max(0, top), turnCount - 1) }
    if isNearBottom == nil { return fallbackToBottom ? turnCount - 1 : 0 }
    return 0
  }
}
