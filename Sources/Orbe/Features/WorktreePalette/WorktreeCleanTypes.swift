import Foundation

enum CleanBranchChoice: Equatable {
  case keep, delete
}

struct CleanDeleteRequest: Equatable {
  let path: String
  let branch: String?
  let head: String
  var operation: GitWorktreeOperationState = .none
  var submoduleCommits: Int?
  var unreferencedCommits: Int?
  var innerWorktrees: Set<String> = []
  let deleteBranch: Bool
  var worktreeAlreadyRemoved = false
}

enum CleanRunState: Equatable {
  case pending
  case skipped
  case running
  case done(branch: String?, pruned: Bool)
  case failed(CleanFailure)
}

enum CleanFailureStep: Equatable {
  case dirty
  case operationInProgress
  case submoduleCommits(Int?)
  case unreferencedCommits(Int?)
  case innerWorktrees(Int?)
  case innerDirty
  case inUse(WorktreeOccupancy)
  case worktree
  case branch
}

struct CleanFailure: Equatable {
  let step: CleanFailureStep
  let log: String
}

enum CleanCancelState: Equatable {
  case available
  case accepted
  case unavailable
}

struct CleanRun: Equatable {
  var requests: [CleanDeleteRequest]
  var states: [CleanRunState]
  var queuedIndices: Set<Int> = []
  var cancelRequested = false
  var hasLanded = false

  var isSettled: Bool {
    !states.contains(.running) && !states.contains(.pending) && queuedIndices.isEmpty
  }

  var cancelState: CleanCancelState {
    guard !hasLanded else { return .unavailable }
    if cancelRequested { return .accepted }
    return queuedIndices.isEmpty ? .unavailable : .available
  }
}

enum CleanPhase: Equatable {
  case selecting, deleting, failed
}

final class CleanRunToken {
  let waiting = GitRunner.Handle()
  var isCancelled: Bool { waiting.isCancelled }
  func cancel() { waiting.cancel() }
}
