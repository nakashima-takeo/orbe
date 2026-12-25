import Foundation

enum CleanBranchChoice: Equatable {
  case keep, delete
}

struct CleanDeleteRequest: Equatable {
  let path: String
  let branch: String?
  let head: String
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
  let waiting = GitRunner.Handle()
  var isCancelled: Bool { waiting.isCancelled }
  func cancel() { waiting.cancel() }
}
