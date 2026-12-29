import Foundation

@MainActor
struct ScmOwnWrites {
  enum Kind {
    case stage([GitStatus.Row])
    case unstage([GitStatus.Row])
    case discard([GitStatus.Row])
    case partialStage(String)
    case partialUnstage(String)
    case partialDiscard(String, trashesFile: Bool)
    case commit(stagingFirst: [GitStatus.Row])
    case undo
    case pull

    var isPartialIndexWrite: Bool {
      switch self {
      case .partialStage, .partialUnstage: true
      default: false
      }
    }
  }

  private struct Entry {
    let kind: Kind
    let operation: SourceControl.Operation
    var finish: Finish?
  }

  private struct Finish {
    let statusNumber: Int
    let outcome: SourceControl.FirstStepOutcome
    let head: GitSeenHead
  }

  private var entries: [Entry] = []
  private(set) var statusNumber = 0
  private(set) var rowsNumber = 0

  mutating func record(_ kind: Kind, _ operation: SourceControl.Operation?) {
    guard let operation else { return }
    entries.append(Entry(kind: kind, operation: operation))
  }

  mutating func statusDidArrive() {
    statusNumber += 1
  }

  mutating func rowsDidApply(builtFrom number: Int) {
    rowsNumber = number
    forgetShown()
  }

  mutating func firstStepDidFinish(
    _ operation: SourceControl.Operation, _ outcome: SourceControl.FirstStepOutcome,
    status: GitStatus?, seesStatus: Bool
  ) {
    guard let index = entries.firstIndex(where: { $0.operation === operation }) else { return }
    entries[index].finish = Finish(
      statusNumber: seesStatus ? statusNumber : statusNumber + 1, outcome: outcome,
      head: status?.branch.map { .at($0.commit, undone: 0) } ?? .movedByOwnWrite)
    forgetShown()
  }

  private mutating func forgetShown() {
    entries.removeAll { $0.finish.map { $0.statusNumber <= rowsNumber } ?? false }
  }

  var hasFailedPartialIndexWrite: Bool {
    entries.contains { entry in
      guard entry.kind.isPartialIndexWrite, let finish = entry.finish else { return false }
      return finish.outcome != .passed
    }
  }

  var pendingPartialTokens: [SourceControl.PartialWriteToken] {
    entries.compactMap { entry in
      guard entry.kind.isPartialIndexWrite, entry.finish == nil else { return nil }
      return entry.operation.partialToken
    }
  }

  func content(_ changes: ScmChanges) -> GitCommitContent {
    let seen = seen(changes)
    return GitCommitContent(
      head: seen.head, staged: seen.staged, unknown: seen.unknown,
      stagingFirst: seen.hasStaged ? [] : Array(seen.committable.values))
  }

  private func seen(_ changes: ScmChanges) -> Seen {
    var seen = Seen(changes)
    for entry in entries { seen.apply(entry.kind, entry.finish) }
    return seen
  }

  private struct Seen {
    var head: GitSeenHead
    var staged: [String: GitStatus.IndexVersion]
    var unknown = Set<String>()
    var committable: [String: GitStatus.Row]

    init(_ changes: ScmChanges) {
      head = .at(changes.head, undone: 0)
      staged = changes.stagedVersions
      committable = Dictionary(
        changes.committable.map { ($0.path, $0.row) }, uniquingKeysWith: { $1 })
    }

    private var hasUndone: Bool {
      if case .at(_, let undone) = head { return undone > 0 }
      return false
    }

    var hasStaged: Bool { !staged.isEmpty || !unknown.isEmpty || hasUndone }

    mutating func apply(_ kind: Kind, _ finish: Finish?) {
      let outcome = finish?.outcome ?? .passed
      let failed = outcome != .passed
      switch kind {
      case .stage(let rows):
        stage(rows)
      case .unstage(let rows):
        unstage(rows, failed: failed)
      case .discard(let rows):
        guard !failed else { return }
        for row in rows { committable[row.path] = nil }
      case .partialStage(let path), .partialUnstage(let path):
        guard !failed else { return }
        staged[path] = nil
        unknown.insert(path)
      case .partialDiscard(let path, let trashesFile):
        guard !failed, trashesFile else { return }
        committable[path] = nil
      case .commit(let first):
        if outcome == .failedAfterStaging { return stage(first) }
        guard !failed else { return }
        staged = [:]
        unknown = []
        for row in first { committable[row.path] = nil }
        head = finish?.head ?? .movedByOwnWrite
      case .undo:
        guard !failed, case .at(let base, let undone) = head else { return }
        head = .at(base, undone: undone + 1)
      case .pull:
        guard !failed else { return }
        head = finish?.head ?? .movedByOwnWrite
      }
    }

    private mutating func stage(_ rows: [GitStatus.Row]) {
      for row in rows {
        for path in row.paths {
          staged[path] = nil
          unknown.insert(path)
        }
        committable[row.path] = nil
      }
    }

    private mutating func unstage(_ rows: [GitStatus.Row], failed: Bool) {
      for row in rows {
        for path in row.paths {
          staged[path] = nil
          if failed || hasUndone { unknown.insert(path) } else { unknown.remove(path) }
        }
        committable[row.path] = row
      }
    }
  }
}
