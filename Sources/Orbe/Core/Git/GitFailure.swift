import Foundation

enum GitFailure: Error, Equatable {
  case timedOut
  case hook(String, status: Int32, output: String)
  case hookTimedOut(String)
  case worktreePathOccupied(path: String, branch: String?)
  case reason(String)
}

enum GitRefreshFailure: Error, Equatable {
  case fetch(GitFailure)
  case fastForward(GitFailure?)
}

enum GitWriteFailure: Error, Equatable {
  case cancelled
  case notManaged
  case authentication
  case unknownHostKey
  case pushRejected
  case remoteRefused(String)
  case conflicted(GitWorktreeOperation)
  case operationInProgress(GitWorktreeOperation)
  case noUpstream
  case upstreamGone(String)
  case noPushDestination
  case detached
  case conflictsRemain
  case contentMismatch
  case headPushed
  case shallowBoundary
  case unsupportedForPartial
  case reason(String)

  static func of(_ output: GitRunner.Output) -> GitWriteFailure? {
    if output.ending == .cancelled { return .cancelled }
    return output.isSuccess ? nil : .reason(GitRepo.failureReason(of: output))
  }

  static func ofRemote(_ output: GitRunner.Output) -> GitWriteFailure? {
    let failure = of(output)
    guard case .reason = failure else { return failure }
    let stderr = output.stderrText
    if stderr.contains("Host key verification failed") { return .unknownHostKey }
    let authentication = [
      "Permission denied (publickey", "Authentication failed", "could not read Username",
      "could not read Password", "terminal prompts disabled",
    ]
    if authentication.contains(where: stderr.contains) { return .authentication }
    return failure
  }
}
