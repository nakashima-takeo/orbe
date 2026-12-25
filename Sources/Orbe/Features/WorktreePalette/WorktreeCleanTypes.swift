import Foundation

enum CleanBranchChoice: Equatable {
  case keep, delete
}

struct CleanDeleteRequest: Equatable {
  let path: String
  let branch: String?
  let head: String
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
  case inUse(WorktreeOccupancy)
  case worktree
  case branch
}

struct CleanFailure: Equatable {
  let step: CleanFailureStep
  let log: String
}

struct CleanRun: Equatable {
  var requests: [CleanDeleteRequest]
  var states: [CleanRunState]
  var hasLanded = false

  var isSettled: Bool { !states.contains(.running) && !states.contains(.pending) }
}

enum CleanPhase: Equatable {
  case selecting, deleting, failed
}

final class CleanRunToken {
  private(set) var isCancelled = false
  func cancel() { isCancelled = true }
}
