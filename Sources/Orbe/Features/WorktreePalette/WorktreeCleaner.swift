import Foundation

enum CleanOutcome: Equatable {
  case succeeded(branch: String?, pruned: Bool)
  case failed(CleanFailure)
}

enum CleanProgress: Equatable {
  case started(path: String)
  case finished(path: String, outcome: CleanOutcome)
}

struct WorktreeCleaner {
  let repo: GitRepo
  let localization: LocalizationStore
  let prunablePaths: Set<String>
  let occupancy: (String) -> WorktreeOccupancy?

  func run(
    _ requests: [CleanDeleteRequest], token: CleanRunToken,
    progress: @escaping (CleanProgress) -> Void, completion: @escaping () -> Void
  ) {
    func step(_ index: Int) {
      guard index < requests.count, !token.isCancelled else {
        completion()
        return
      }
      let request = requests[index]
      progress(.started(path: request.path))
      delete(request) { outcome in
        progress(.finished(path: request.path, outcome: outcome))
        step(index + 1)
      }
    }
    step(0)
  }

  private func delete(_ request: CleanDeleteRequest, finish: @escaping (CleanOutcome) -> Void) {
    guard !request.worktreeAlreadyRemoved else {
      return deleteBranch(request, pruned: hasLostWorktree(request), finish: finish)
    }
    var pruned = false
    repo.removeWorktree(
      path: request.path,
      unless: { verdict in
        pruned = hasLostWorktree(request)
        check(request, pruned: pruned, verdict: verdict)
      },
      completion: { removal in
        switch removal {
        case .removed: deleteBranch(request, pruned: pruned, finish: finish)
        case .refused(let failure): finish(.failed(failure))
        case .failed(let failure): finish(.failed(cleanFailure(.worktree, failure)))
        }
      })
  }

  private func hasLostWorktree(_ request: CleanDeleteRequest) -> Bool {
    prunablePaths.contains(request.path)
      && !FileManager.default.fileExists(
        atPath: (request.path as NSString).appendingPathComponent(".git"))
  }

  private func check(
    _ request: CleanDeleteRequest, pruned: Bool, verdict: @escaping (CleanFailure?) -> Void
  ) {
    func checkOccupancy() -> CleanFailure? {
      occupancy(request.path).map { CleanFailure(step: .inUse($0), log: "") }
    }
    if let failure = checkOccupancy() { return verdict(failure) }
    guard !pruned else { return verdict(nil) }
    repo.worktreeIsClean(at: request.path) { isClean in
      guard isClean else { return verdict(CleanFailure(step: .dirty, log: "")) }
      guard GitWorktreeOperationProbe.detect(worktreeAt: request.path) == .none else {
        return verdict(CleanFailure(step: .operationInProgress, log: ""))
      }
      verdict(checkOccupancy())
    }
  }

  private func deleteBranch(
    _ request: CleanDeleteRequest, pruned: Bool, finish: @escaping (CleanOutcome) -> Void
  ) {
    guard let branch = request.branch, request.deleteBranch else {
      return finish(.succeeded(branch: nil, pruned: pruned))
    }
    repo.deleteBranch(name: branch, expectedOid: request.head) { failure in
      if let failure { return finish(.failed(cleanFailure(.branch, failure))) }
      finish(.succeeded(branch: branch, pruned: pruned))
    }
  }

  private func cleanFailure(
    _ step: CleanFailureStep, _ failure: GitWorktreeCleanFailure
  ) -> CleanFailure {
    let log =
      failure.timedOut && failure.log.isEmpty ? localization.string(.gitTimedOut) : failure.log
    return CleanFailure(step: step, log: log)
  }
}
