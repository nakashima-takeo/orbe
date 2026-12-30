import Foundation

@Observable final class WorktreeCleanModel {
  private(set) var rows: [CleanRow] = []
  var classificationPending = false
  private(set) var cursor = 0
  private(set) var failureCursor = 0
  private(set) var checked: Set<String> = []
  private(set) var branchChoice: [String: CleanBranchChoice] = [:]
  private(set) var run: CleanRun?
  private(set) var runToken: CleanRunToken?
  private var settled: Set<String> = []
  private var manuallyToggled: Set<String> = []
  private var retryFailureAnchor: (path: String, previous: Int)?

  var selectableRows: [CleanRow] { rows.filter { $0.group != .inUse && $0.isReady } }

  var phase: CleanPhase {
    guard let run else { return .selecting }
    return run.isSettled && run.hasLanded ? .failed : .deleting
  }

  var cancelState: CleanCancelState { run?.cancelState ?? .unavailable }

  func apply(rows: [CleanRow]) {
    guard phase == .selecting else { return }
    let anchor = cursorRow?.id
    let previous = cursor
    self.rows = rows
    let ids = Set(rows.map(\.id))
    checked.formIntersection(ids)
    let deletable = Set(rows.filter(\.canDeleteBranch).map(\.id))
    branchChoice = branchChoice.filter { deletable.contains($0.key) }
    settled.formIntersection(ids)
    manuallyToggled.formIntersection(ids)
    for row in rows where row.isReady {
      if settled.insert(row.id).inserted && row.group == .safe {
        checked.insert(row.id)
      } else if row.group != .safe && !manuallyToggled.contains(row.id) {
        checked.remove(row.id)
      }
    }
    restoreCursor(anchor: anchor, previous: previous)
  }

  private func restoreCursor(anchor: String?, previous: Int) {
    let rows = selectableRows
    if let anchor, let index = rows.firstIndex(where: { $0.id == anchor }) {
      cursor = index
      return
    }
    cursor = rows.isEmpty ? 0 : min(previous, rows.count - 1)
  }

  func isChecked(_ row: CleanRow) -> Bool { checked.contains(row.id) }

  func branchChoice(of row: CleanRow) -> CleanBranchChoice { branchChoice[row.id] ?? .keep }

  func canChooseBranch(_ row: CleanRow) -> Bool {
    row.group == .caution && row.canDeleteBranch && isChecked(row)
  }

  func showsBranchDeletion(_ row: CleanRow) -> Bool {
    canChooseBranch(row) && branchChoice(of: row) == .delete
  }

  var cursorRow: CleanRow? {
    let rows = selectableRows
    return rows.indices.contains(cursor) ? rows[cursor] : nil
  }

  func move(_ direction: Int) {
    switch phase {
    case .selecting:
      let count = selectableRows.count
      guard count > 0 else { return }
      cursor = (cursor + direction + count) % count
    case .failed:
      let count = failedIndices.count
      guard count > 0 else { return }
      failureCursor = (failureCursor + direction + count) % count
    case .deleting:
      break
    }
  }

  func toggleAtCursor() {
    guard phase == .selecting, let row = cursorRow else { return }
    setChecked(!checked.contains(row.id), at: row.id)
  }

  func toggle(at rowID: String) {
    guard phase == .selecting, let index = selectableRows.firstIndex(where: { $0.id == rowID })
    else { return }
    cursor = index
    setChecked(!checked.contains(rowID), at: rowID)
  }

  func chooseBranch(_ choice: CleanBranchChoice) {
    guard phase == .selecting, let row = cursorRow, canChooseBranch(row) else { return }
    branchChoice[row.id] = choice
  }

  func cycleBranchChoice() {
    guard let row = cursorRow else { return }
    chooseBranch(branchChoice(of: row) == .keep ? .delete : .keep)
  }

  var checkedRows: [CleanRow] { selectableRows.filter { checked.contains($0.id) } }

  var selectedCount: Int { checkedRows.count }

  var branchDeleteCount: Int { checkedRows.filter { deletesBranch($0) }.count }

  var canExecute: Bool { selectedCount > 0 && phase == .selecting }

  func deletesBranch(_ row: CleanRow) -> Bool {
    switch row.group {
    case .safe: return row.deletesBranchImplicitly
    case .caution: return branchChoice(of: row) == .delete
    case .inUse: return false
    }
  }

  func requests() -> [CleanDeleteRequest] {
    let rows = checkedRows.reduce(into: [CleanRow]()) { ordered, row in
      let outer = ordered.firstIndex { $0.innerWorktrees.contains(row.id) }
      ordered.insert(row, at: outer ?? ordered.endIndex)
    }
    let chosen = Set(rows.map(\.id))
    return rows.map {
      CleanDeleteRequest(
        path: $0.id, branch: $0.branch, head: $0.head, operation: $0.operation,
        submoduleCommits: $0.submoduleCommits, unreferencedCommits: $0.unreferencedCommits,
        innerWorktrees: $0.innerWorktrees.subtracting(chosen), deleteBranch: deletesBranch($0))
    }
  }

  @discardableResult
  func beginRun(_ requests: [CleanDeleteRequest]) -> CleanRunToken {
    let token = CleanRunToken()
    run = CleanRun(
      requests: requests, states: Array(repeating: .pending, count: requests.count),
      queuedIndices: Set(requests.indices))
    runToken = token
    failureCursor = 0
    retryFailureAnchor = nil
    return token
  }

  func markRunning(path: String) { setState(.running, at: path) }

  func markFinished(path: String, outcome: CleanOutcome) {
    switch outcome {
    case .succeeded(let branch, let pruned):
      setState(.done(branch: branch, pruned: pruned), at: path)
    case .failed(let failure): setState(.failed(failure), at: path)
    }
  }

  func cancelRun() {
    guard phase == .deleting, var run, run.cancelState == .available else { return }
    runToken?.cancel()
    run.cancelRequested = true
    run.queuedIndices.removeAll()
    for index in run.states.indices where run.states[index] == .pending {
      run.states[index] = .skipped
    }
    self.run = run
  }

  func markLanded() {
    guard var run, !run.hasLanded else { return }
    run.hasLanded = true
    self.run = run
    if let anchor = retryFailureAnchor {
      retryFailureAnchor = nil
      restoreFailureCursor(in: run, anchor: anchor.path, previous: anchor.previous)
    } else {
      failureCursor = 0
    }
  }

  func endRun() {
    run = nil
    runToken = nil
    retryFailureAnchor = nil
  }

  func retryRequests(path: String? = nil) -> [CleanDeleteRequest] {
    guard phase == .failed, var run else { return [] }
    var out: [CleanDeleteRequest] = []
    for index in run.states.indices {
      if let path, run.requests[index].path != path { continue }
      guard case .failed(let failure) = run.states[index] else { continue }
      if failure.step == .branch { run.requests[index].worktreeAlreadyRemoved = true }
      run.queuedIndices.insert(index)
      out.append(run.requests[index])
    }
    guard !out.isEmpty else { return [] }
    if let path {
      let previous = failedIndices.firstIndex(where: { run.requests[$0].path == path }) ?? 0
      retryFailureAnchor = (path: path, previous: previous)
    } else {
      retryFailureAnchor = nil
    }
    run.cancelRequested = false
    run.hasLanded = false
    self.run = run
    runToken = CleanRunToken()
    failureCursor = 0
    return out
  }

  @discardableResult
  func selectFailure(path: String) -> Bool {
    guard phase == .failed, let run,
      let index = failedIndices.firstIndex(where: { run.requests[$0].path == path })
    else { return false }
    failureCursor = index
    return true
  }

  var totalCount: Int { run?.requests.count ?? 0 }

  var doneCount: Int {
    run?.states.filter {
      if case .done = $0 { return true }
      return false
    }.count ?? 0
  }

  var failedCount: Int { failedIndices.count }

  var settledCount: Int { doneCount + failedCount }

  var scrollTargetID: String? {
    switch phase {
    case .selecting: return cursorRow?.id
    case .deleting:
      guard let run, let index = run.states.firstIndex(of: .running) else { return nil }
      return run.requests[index].path
    case .failed: return failureTargetPath
    }
  }

  var failedIndices: [Int] {
    guard let run else { return [] }
    return run.states.indices.filter {
      if case .failed = run.states[$0] { return true }
      return false
    }
  }

  var failureTargetPath: String? {
    let indices = failedIndices
    guard indices.indices.contains(failureCursor), let run else { return nil }
    return run.requests[indices[failureCursor]].path
  }

  var openableFailurePath: String? {
    guard let path = failureTargetPath, let run,
      let index = run.requests.firstIndex(where: { $0.path == path }),
      case .failed(let failure) = run.states[index], failure.step != .branch
    else { return nil }
    return path
  }

  private func restoreFailureCursor(in run: CleanRun, anchor: String, previous: Int) {
    let indices = failedIndices
    if let index = indices.firstIndex(where: { run.requests[$0].path == anchor }) {
      failureCursor = index
      return
    }
    failureCursor = indices.isEmpty ? 0 : min(previous, indices.count - 1)
  }

  private func setChecked(_ isOn: Bool, at rowID: String) {
    manuallyToggled.insert(rowID)
    if isOn {
      checked.insert(rowID)
    } else {
      checked.remove(rowID)
    }
  }

  private func setState(_ state: CleanRunState, at path: String) {
    guard var run, let index = run.requests.firstIndex(where: { $0.path == path }) else { return }
    run.queuedIndices.remove(index)
    run.states[index] = state
    self.run = run
  }
}
