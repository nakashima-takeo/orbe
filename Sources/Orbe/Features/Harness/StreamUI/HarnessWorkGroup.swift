import Foundation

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
    case delegate
    case report
    case group
    case question
    case answer
    case autoApproved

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
      case .delegate: .key(.harnessLogVerbDelegate)
      case .report: .key(.harnessLogVerbReport)
      case .group: .raw("Group")
      case .question: .key(.harnessLogVerbQuestion)
      case .answer: .key(.harnessLogVerbAnswer)
      case .autoApproved: .key(.harnessLogVerbAutoApproved)
      }
    }

    var usesProseLabel: Bool {
      switch self {
      case .thought, .delegate, .report, .question, .answer, .autoApproved:
        true
      case .read, .edit, .execute, .search, .fetch, .tool, .skill, .group:
        false
      }
    }

    var usesProseVerb: Bool {
      switch self {
      case .thought, .delegate, .report, .answer, .autoApproved:
        true
      case .read, .edit, .execute, .search, .fetch, .tool, .skill, .group, .question:
        false
      }
    }

    var usesProseMain: Bool {
      switch self {
      case .thought, .delegate, .report, .question, .answer:
        true
      case .read, .edit, .execute, .search, .fetch, .tool, .skill, .group, .autoApproved:
        false
      }
    }
  }

  let id: String
  let category: Category
  let log: HarnessStreamLogItem
  let isAuxiliary: Bool
  let isFailed: Bool
}

struct HarnessWorkGroup: Identifiable, Equatable {
  struct BreakdownEntry: Equatable {
    let category: HarnessWorkStep.Category
    let count: Int
  }

  let id: String
  let steps: [HarnessWorkStep]
  let workStepCount: Int
  let breakdown: [BreakdownEntry]
  let delegatedAgents: [String]
  let totalDiffStats: HarnessDiffStats?
  let failedCount: Int
  let isThoughtOnly: Bool

  init(id: String, steps: [HarnessWorkStep], delegatedAgents: [String] = []) {
    self.id = id
    self.steps = steps
    self.delegatedAgents = delegatedAgents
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
    isThoughtOnly = !entries.isEmpty && entries.allSatisfy { $0.category == .thought }
  }

  var activeSummaryStep: HarnessWorkStep? {
    steps.last { !$0.isAuxiliary }
  }

  var singlePrimaryStep: HarnessWorkStep? {
    workStepCount == 1 ? steps.first { !$0.isAuxiliary } : nil
  }

  var isExpandable: Bool {
    steps.count > 1
      || (steps.first?.log.isExpandable ?? false)
      || (steps.first?.log.openSessionId != nil)
  }

  var singleStepFileReference: HarnessLocalPathReference? {
    steps.count == 1 ? steps.first?.log.fileReference : nil
  }

  var usesSingleStepDirectBody: Bool {
    guard steps.count == 1, let first = steps.first else { return false }
    return first.log.isExpandable && first.log.openSessionId == nil && first.log.modelPair == nil
  }
}

extension HarnessWorkGroup {
  func headline(_ localization: LocalizationStore) -> String {
    guard isThoughtOnly else {
      return localization.plural(
        workStepCount, one: .harnessWorkStepsOne, other: .harnessWorkStepsOther)
    }
    if workStepCount == 1 { return localization.string(.harnessWorkThought) }
    return localization.format(.harnessWorkThoughtCount, workStepCount)
  }

  func summary(
    _ localization: LocalizationStore, now: Date = Date()
  ) -> (text: String, isMono: Bool)? {
    if isThoughtOnly {
      let excerpt =
        activeSummaryStep.map { $0.log.main.resolve(with: localization, now: now) } ?? ""
      return excerpt.isEmpty ? nil : (excerpt, false)
    }
    if let single = singlePrimaryStep {
      let verb = single.category.label.resolve(with: localization, now: now)
      let main = single.log.main.resolve(with: localization, now: now)
      let text = main.isEmpty ? verb : "\(verb) · \(main)"
      return (text, !single.category.usesProseLabel)
    }
    if !delegatedAgents.isEmpty {
      return (delegatedAgents.joined(separator: ", "), false)
    }
    let breakdown = breakdown.map {
      "\($0.category.label.resolve(with: localization, now: now)) \($0.count)"
    }
    return breakdown.isEmpty ? nil : (breakdown.joined(separator: " · "), false)
  }
}
