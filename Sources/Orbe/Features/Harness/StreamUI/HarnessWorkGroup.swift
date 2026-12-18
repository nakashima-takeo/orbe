import Foundation

/// 作業まとめ行の 1 ステップ。実作業（ツール・思考・孤立遅延差分・スキル受付）と付随記録（自動許可）を区別する。
struct HarnessWorkStep: Identifiable, Equatable {
  enum Category: Equatable {
    case read
    case edit
    case execute
    case search
    case fetch
    case tool
    case skill
    case thought
    case autoApproved

    /// 内訳・ステップ行の動詞。ツール系は既存のツール動詞、思考と自動許可はローカライズ語。
    var label: HarnessDisplayText {
      switch self {
      case .read: .raw("Read")
      case .edit: .raw("Edit")
      case .execute: .raw("Bash")
      case .search: .raw("Search")
      case .fetch: .raw("Fetch")
      case .tool: .raw("Tool")
      case .skill: .raw("Skill")
      case .thought: .key(.harnessWorkThought)
      case .autoApproved: .key(.harnessLogVerbAutoApproved)
      }
    }

    /// 動詞をサンセリフで描くか（ツール系は等幅）。
    var usesProseVerb: Bool { self == .thought || self == .autoApproved }
  }

  let id: String
  let category: Category
  let log: HarnessStreamLogItem
  let isAuxiliary: Bool
  let isFailed: Bool
  let isRunning: Bool
}

/// 発話と回答本文の間に連続する作業ステップを 1 行へ畳む作業グループ。集計は実作業ステップのみを対象とする。
struct HarnessWorkGroup: Identifiable, Equatable {
  struct BreakdownEntry: Equatable {
    let category: HarnessWorkStep.Category
    let count: Int
  }

  let id: String
  let steps: [HarnessWorkStep]
  let workStepCount: Int
  let breakdown: [BreakdownEntry]
  let totalDiffStats: HarnessDiffStats?
  let failedCount: Int
  let isRunning: Bool
  let isThoughtOnly: Bool

  init(id: String, steps: [HarnessWorkStep]) {
    self.id = id
    self.steps = steps
    var entries: [BreakdownEntry] = []
    var primaryCount = 0
    var added = 0
    var removed = 0
    for step in steps {
      if let stats = step.log.diffStats {
        added += stats.added
        removed += stats.removed
      }
      guard !step.isAuxiliary else { continue }
      primaryCount += 1
      if let index = entries.firstIndex(where: { $0.category == step.category }) {
        entries[index] = BreakdownEntry(category: step.category, count: entries[index].count + 1)
      } else {
        entries.append(BreakdownEntry(category: step.category, count: 1))
      }
    }
    workStepCount = primaryCount
    breakdown = entries
    totalDiffStats =
      added > 0 || removed > 0 ? HarnessDiffStats(added: added, removed: removed) : nil
    failedCount = steps.filter(\.isFailed).count
    isRunning = steps.contains(where: \.isRunning)
    isThoughtOnly = !entries.isEmpty && entries.allSatisfy { $0.category == .thought }
  }

  /// 要約に示すステップ。実行中の実作業ステップがあればその最後、なければ最後の実作業ステップ。
  var activeSummaryStep: HarnessWorkStep? {
    steps.last { !$0.isAuxiliary && $0.isRunning } ?? steps.last { !$0.isAuxiliary }
  }

  var singlePrimaryStep: HarnessWorkStep? {
    workStepCount == 1 ? steps.first { !$0.isAuxiliary } : nil
  }

  var isExpandable: Bool { steps.count > 1 || (steps.first?.log.isExpandable ?? false) }

  /// 単一ステップの詳細ボディをまとめ行の直下へ直接出すか（ステップ一覧を経由しない）。
  var usesSingleStepDirectBody: Bool {
    steps.count == 1 && (steps.first?.log.isExpandable ?? false)
  }
}
