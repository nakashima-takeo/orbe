import Foundation

/// セッション内ハンドオフの境界線（自動引き継ぎの理由を含む）と、全候補枯渇の展開可能な 1 行ログ。
extension HarnessStreamEntryMapper {
  static func mapParentHandoff(
    id: String,
    entry: HarnessParentHandoffEntry,
    context: Context
  ) -> HarnessParentHandoffItem {
    HarnessParentHandoffItem(
      id: id,
      fromPair: .modelPair(kind: entry.fromKind, model: entry.fromModel),
      toPair: .modelPair(kind: entry.toKind, model: entry.toModel),
      reason: handoffReason(entry, context: context),
      recentTurnCount: entry.recentTurnCount,
      changedFiles: entry.changedFiles.map {
        HarnessParentHandoffFileItem(
          displayPath: HarnessTextSanitizer.sanitizeTitle($0.path, limit: 240), path: $0.path,
          addedLines: $0.addedLines, removedLines: $0.removedLines)
      },
      totalChangedFileCount: entry.totalChangedFileCount,
      resumableChildren: entry.resumableChildren.map {
        HarnessParentHandoffChildItem(
          id: $0.id, role: $0.role.map { HarnessTextSanitizer.sanitizeTitle($0) },
          modelPair: .modelPair(kind: $0.kind, model: $0.model),
          canOpen: context.sessionsById[$0.id] != nil)
      },
      totalResumableChildCount: entry.totalResumableChildCount,
      excludedMCPServers: entry.excludedMCPServers.map {
        HarnessExcludedMCPServer(
          name: HarnessTextSanitizer.sanitizeTitle($0.name), reason: $0.reason)
      }
    )
  }

  /// 全候補枯渇の 1 行ログ。回復待ちは、表示中セッションが待機中で、当該ログが解消前の最新の待機ログのときだけ
  /// 待機中ドットにする。残り時間は描画時刻から求める。
  static func mapFallbackExhausted(
    id: String,
    mode: HarnessFallbackExhaustedEntry.Mode,
    detail: HarnessFallbackExhaustedDetail,
    isWaiting: Bool
  ) -> HarnessStreamLogItem {
    let dot: HarnessStreamLogItem.DotKind
    let verb: L10nKey
    switch mode {
    case .waitingRecovery:
      dot = isWaiting ? .waiting : .idle
      verb = isWaiting ? .harnessLogVerbWaiting : .harnessLogVerbWaited
    case .stopped:
      dot = .failure
      verb = .harnessLogVerbStopped
    }
    var body = BodyBuilder()
    for (offset, candidate) in detail.candidates.enumerated() {
      body.appendDetailLine(exhaustedCandidateLine(rank: offset + 1, candidate: candidate))
    }
    return makeLog(
      id: id, dot: dot, verb: .key(verb), main: .key(.harnessLogFallbackExhaustedMain),
      note: detail.earliestRecoveryAt.map {
        .remaining(resetsAt: $0, format: .harnessLogNoteEarliestRecovery, elapsed: .raw(""))
      },
      bodyBlocks: body.build())
  }

  /// 展開行 1 件（`1. opus-4-7 (claude) — 5h 上限（42m）`）。
  private static func exhaustedCandidateLine(
    rank: Int,
    candidate: HarnessFallbackExhaustedCandidate
  ) -> HarnessDisplayText {
    let pair = HarnessModelPairParts.modelPair(kind: candidate.kind, model: candidate.model)
    var parts: [HarnessDisplayText] = [
      .raw("\(rank). \(pair.plainText) — "),
      exhaustedReasonText(candidate.reason),
    ]
    if let resetAtMs = candidate.reason.resetAtMs {
      parts.append(
        .remaining(
          resetsAt: HarnessConversationPersistence.date(resetAtMs),
          format: .harnessExhaustedRemaining, elapsed: .raw("")))
    }
    return .joined(separator: "", parts)
  }

  private static func exhaustedReasonText(
    _ reason: HarnessFallbackExhaustedCandidateReason
  ) -> HarnessDisplayText {
    switch reason {
    case .quotaExhausted(let poolLabel, _):
      guard let poolLabel else { return .key(.harnessExhaustedReasonQuota) }
      return .formatString(
        .harnessExhaustedReasonQuotaPool, HarnessTextSanitizer.sanitizeTitle(poolLabel, limit: 40))
    case .thresholdReached(let poolLabel, let percent, _):
      guard let poolLabel else { return .formatCount(.harnessExhaustedReasonThreshold, percent) }
      return .formatStrings(
        .harnessExhaustedReasonThresholdPool,
        [HarnessTextSanitizer.sanitizeTitle(poolLabel, limit: 40), String(percent)])
    case .poolReserved:
      return .key(.harnessExhaustedReasonReserved)
    case .adapterUnavailable:
      return .key(.harnessExhaustedReasonAdapter)
    case .switchFailed(let detail):
      return .formatString(
        .harnessExhaustedReasonSwitchFailed, HarnessTextSanitizer.sanitizeTitle(detail, limit: 100))
    }
  }

  /// 境界線の自動引き継ぎ理由（手動の切替は `nil`）。
  static func handoffReason(
    _ entry: HarnessParentHandoffEntry,
    context: Context
  ) -> HarnessHandoffReasonItem? {
    guard entry.trigger != .manual else { return nil }
    return HarnessHandoffReasonItem(
      trigger: entry.trigger,
      fromKind: entry.fromKind,
      poolLabel: entry.reasonPoolLabel.map { HarnessTextSanitizer.sanitizeTitle($0, limit: 40) },
      thresholdPercent: entry.reasonThresholdPercent,
      resetAt: entry.reasonResetAt,
      recoveredFromWait: entry.recoveredFromWait,
      candidateRank: entry.candidateRank,
      isChild: !context.isRootSession,
      role: context.sessionRole.map { HarnessTextSanitizer.sanitizeTitle($0) })
  }
}
