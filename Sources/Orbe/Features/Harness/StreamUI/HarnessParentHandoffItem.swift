import Foundation

struct HarnessParentHandoffChildItem: Identifiable, Equatable, Sendable {
  let id: String
  let role: String?
  let modelPair: HarnessModelPairParts
  let canOpen: Bool
}

struct HarnessParentHandoffFileItem: Equatable, Sendable {
  let displayPath: String
  let path: String
  let addedLines: Int?
  let removedLines: Int?
}

struct HarnessParentHandoffItem: Identifiable, Equatable, Sendable {
  let id: String
  let fromPair: HarnessModelPairParts
  let toPair: HarnessModelPairParts
  let reason: HarnessHandoffReasonItem?
  let recentTurnCount: Int
  let changedFiles: [HarnessParentHandoffFileItem]
  let totalChangedFileCount: Int
  let resumableChildren: [HarnessParentHandoffChildItem]
  let totalResumableChildCount: Int
  let excludedMCPServers: [HarnessExcludedMCPServer]
}

extension HarnessParentHandoffItem {
  enum DetailLine: Equatable, Sendable {
    case text(HarnessDisplayText)
    case heading(HarnessDisplayText)
    case changedFile(HarnessParentHandoffFileItem)
    case child(HarnessParentHandoffChildItem)
    case more(HarnessDisplayText)
  }

  var dividerLabels: (from: String, to: String) {
    Self.dividerLabels(from: fromPair, to: toPair)
  }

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

  func excludedMCPNote(_ localization: LocalizationStore) -> String? {
    guard !excludedMCPServers.isEmpty else { return nil }
    return localization.plural(
      excludedMCPServers.count, one: .harnessLogNoteMCPExcludedOne,
      other: .harnessLogNoteMCPExcludedOther)
  }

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

struct HarnessHandoffReasonItem: Equatable, Sendable {
  let trigger: HarnessHandoffTrigger
  let fromKind: HarnessAgentKind
  let poolLabel: String?
  let thresholdPercent: Int?
  let resetAt: Date?
  let recoveredFromWait: Bool
  let candidateRank: Int?
  let isChild: Bool
  let role: String?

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
  var labelKey: L10nKey {
    switch self {
    case .manual, .quotaExhausted: .harnessHandoffTriggerQuota
    case .thresholdReached: .harnessHandoffTriggerThreshold
    case .poolReserved: .harnessHandoffTriggerReserved
    case .adapterUnavailable: .harnessHandoffTriggerAdapter
    }
  }
}
