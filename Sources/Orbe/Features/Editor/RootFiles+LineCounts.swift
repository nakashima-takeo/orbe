import Foundation

extension RootFiles {
  enum CountedDiffKind: Hashable {
    case workingTree
    case staged
    case allChanges
  }

  struct CountedDiff: Hashable {
    let path: String
    let kind: CountedDiffKind
  }

  @MainActor @Observable
  final class LineCounts {
    private(set) var values: [CountedDiff: GitLineCounts] = [:]
    @ObservationIgnored fileprivate var isReading = false
    @ObservationIgnored fileprivate var again = false

    subscript(_ diff: CountedDiff) -> GitLineCounts? { values[diff] }

    func keep(_ wanted: Set<CountedDiff>) {
      guard values.keys.contains(where: { !wanted.contains($0) }) else { return }
      values = values.filter { wanted.contains($0.key) }
    }

    fileprivate func set(_ counts: GitLineCounts, of diff: CountedDiff) {
      if values[diff] != counts { values[diff] = counts }
    }
  }

  func requestLineCountsRefresh() {
    guard repo != nil, status != nil, !countedDiffs.isEmpty else { return }
    if lineCounts.isReading {
      lineCounts.again = true
      return
    }
    lineCounts.isReading = true
    readLineCounts(Array(countedDiffs)[...])
  }

  private func readLineCounts(_ pending: ArraySlice<CountedDiff>) {
    guard let repo, let status, let next = pending.first else {
      lineCounts.isReading = false
      if lineCounts.again {
        lineCounts.again = false
        requestLineCountsRefresh()
      }
      return
    }
    repo.lineCounts(of: next.path, in: Self.fileDiff(next, status)) { [weak self] counts in
      guard let self else { return }
      if let counts, countedDiffs.contains(next) { lineCounts.set(counts, of: next) }
      readLineCounts(pending.dropFirst())
    }
  }

  private static func fileDiff(_ diff: CountedDiff, _ status: GitStatus) -> GitFileDiff {
    let entry = status.entries[diff.path]
    switch diff.kind {
    case .workingTree:
      return entry?.unstaged == .untracked ? .untracked : .workingTree
    case .staged:
      return .staged(originalPath: entry?.originalPath)
    case .allChanges:
      guard let entry else {
        let kind: GitStatus.EntryKind = status.branch?.commit != nil ? .file : .absent
        return .headToWorkingTree(head: kind, workingTree: kind)
      }
      return .headToWorkingTree(
        head: entry.head, workingTree: entry.workingTree,
        originalPath: entry.originalPath, removedFromIndex: entry.staged == .deleted)
    }
  }
}
