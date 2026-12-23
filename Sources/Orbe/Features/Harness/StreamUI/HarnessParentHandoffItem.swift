import Foundation

/// 親ハンドオフで引き継いだ、続きを開ける子セッション。
struct HarnessParentHandoffChildItem: Identifiable, Equatable, Sendable {
  let id: String
  /// 役割なしの子は `nil`。
  let role: String?
  let modelPair: HarnessModelPairParts
  /// 会話内に残っていて開けるか。
  let canOpen: Bool
}

/// 引き継ぎ要約の変更ファイル。
struct HarnessParentHandoffFileItem: Equatable, Sendable {
  /// 表示用に無害化・短縮したパス。
  let displayPath: String
  /// 記録済みのパス（会話の `cwd` 基準の相対パスか絶対パス）。
  let path: String
  let addedLines: Int?
  let removedLines: Int?
}

/// セッション内ハンドオフの境界線（`<旧モデル> → <新モデル>`）と引き継ぎ要約。表示文字列は無害化済み。
struct HarnessParentHandoffItem: Identifiable, Equatable, Sendable {
  let id: String
  let fromPair: HarnessModelPairParts
  let toPair: HarnessModelPairParts
  /// 自動引き継ぎの理由（手動の切替は `nil`）。
  let reason: HarnessHandoffReasonItem?
  let recentTurnCount: Int
  let changedFiles: [HarnessParentHandoffFileItem]
  let totalChangedFileCount: Int
  let resumableChildren: [HarnessParentHandoffChildItem]
  let totalResumableChildCount: Int
  /// 新しい CLI への接続時に送信しなかった外部 MCP サーバー。
  let excludedMCPServers: [HarnessExcludedMCPServer]
}

// MARK: - 文言

extension HarnessParentHandoffItem {
  /// 引き継ぎ要約の 1 行。
  enum DetailLine: Equatable, Sendable {
    case text(HarnessDisplayText)
    case heading(HarnessDisplayText)
    case changedFile(HarnessParentHandoffFileItem)
    case child(HarnessParentHandoffChildItem)
    /// 載せきれなかった残りの件数。
    case more(HarnessDisplayText)
  }

  /// 境界線の両側のモデル名。
  var dividerLabels: (from: String, to: String) {
    Self.dividerLabels(from: fromPair, to: toPair)
  }

  /// 通常は短いモデル名同士（未設定は CLI 名）、別 CLI で短縮表記が一致するときのみ CLI を併記する。
  static func dividerLabels(
    from: HarnessModelPairParts, to: HarnessModelPairParts
  ) -> (from: String, to: String) {
    let fromShort = from.shortDisplayLabel
    let toShort = to.shortDisplayLabel
    if fromShort == toShort, from.cli != to.cli {
      return (from.plainText, to.plainText)
    }
    return (fromShort, toShort)
  }

  /// 境界線に添える除外 MCP の件数（除外が無ければ `nil`）。
  func excludedMCPNote(_ localization: LocalizationStore) -> String? {
    guard !excludedMCPServers.isEmpty else { return nil }
    return localization.plural(
      excludedMCPServers.count, one: .harnessLogNoteMCPExcludedOne,
      other: .harnessLogNoteMCPExcludedOther)
  }

  /// 引き継ぎ要約の行（表示順）。
  var detailLines: [DetailLine] {
    var lines: [DetailLine] = []
    if let reason {
      lines.append(.text(.handoffReason(reason)))
    }
    if recentTurnCount > 0 {
      lines.append(.text(.formatCount(.harnessHandoffSummaryRecentTurns, recentTurnCount)))
    }
    if totalChangedFileCount > 0 {
      lines.append(
        .heading(.formatCount(.harnessHandoffSummaryChangedFiles, totalChangedFileCount)))
      lines += changedFiles.map { .changedFile($0) }
      lines += Self.moreLines(totalChangedFileCount - changedFiles.count)
    }
    if totalResumableChildCount > 0 {
      lines.append(
        .heading(.formatCount(.harnessHandoffSummaryChildren, totalResumableChildCount)))
      lines += resumableChildren.map { .child($0) }
      lines += Self.moreLines(totalResumableChildCount - resumableChildren.count)
    }
    lines += excludedMCPServers.map {
      .text(.formatString(HarnessStreamEntryMapper.mcpExclusionKey($0.reason), $0.name))
    }
    return lines
  }

  private static func moreLines(_ count: Int) -> [DetailLine] {
    count > 0 ? [.more(.formatCount(.harnessHandoffSummaryMore, count))] : []
  }
}

/// 自動引き継ぎの理由（展開時の理由行）。残り時間は描画時刻から求める。
struct HarnessHandoffReasonItem: Equatable, Sendable {
  let trigger: HarnessHandoffTrigger
  let fromKind: HarnessAgentKind
  let poolLabel: String?
  let thresholdPercent: Int?
  let resetAt: Date?
  let recoveredFromWait: Bool
  let candidateRank: Int?
  /// 子セッションの境界か（親は `false`）。
  let isChild: Bool
  /// 子セッションの役割（役割なしの子・親は `nil`）。
  let role: String?

  /// 展開時の理由行（例: `claude の 5h 枠上限（回復 42m）により自動引き継ぎ`）。
  func text(now: Date, localization: LocalizationStore) -> String {
    var cause = causeText(localization)
    if let remaining = HarnessUsagePresentation.formatResetRemaining(resetsAt: resetAt, now: now) {
      cause += localization.format(.harnessHandoffCauseRecovery, remaining)
    }
    if recoveredFromWait { return localization.format(.harnessHandoffTailRecovered, cause) }
    guard isChild, let rank = candidateRank else {
      return localization.format(.harnessHandoffTailRoot, cause)
    }
    if let role { return localization.format(.harnessHandoffTailChildRole, cause, role, rank) }
    return localization.format(.harnessHandoffTailChild, cause, rank)
  }

  private func causeText(_ localization: LocalizationStore) -> String {
    let cli = fromKind.rawValue
    switch trigger {
    case .thresholdReached:
      if let percent = thresholdPercent {
        if let poolLabel {
          return localization.format(.harnessHandoffCauseThresholdPool, cli, poolLabel, percent)
        }
        return localization.format(.harnessHandoffCauseThreshold, cli, percent)
      }
    case .poolReserved:
      return localization.format(.harnessHandoffCauseReserved, cli)
    case .adapterUnavailable:
      return localization.format(.harnessHandoffCauseAdapter, cli)
    case .manual, .quotaExhausted:
      break
    }
    if let poolLabel { return localization.format(.harnessHandoffCauseQuotaPool, cli, poolLabel) }
    return localization.format(.harnessHandoffCauseQuota, cli)
  }
}

extension HarnessHandoffTrigger {
  /// 同一 CLI の自動モデル切替ログに添える契機ラベル。
  var labelKey: L10nKey {
    switch self {
    case .manual, .quotaExhausted: .harnessHandoffTriggerQuota
    case .thresholdReached: .harnessHandoffTriggerThreshold
    case .poolReserved: .harnessHandoffTriggerReserved
    case .adapterUnavailable: .harnessHandoffTriggerAdapter
    }
  }
}
