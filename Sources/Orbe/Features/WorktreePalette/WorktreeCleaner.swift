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
    let pruned =
      prunablePaths.contains(request.path)
      && !FileManager.default.fileExists(
        atPath: (request.path as NSString).appendingPathComponent(".git"))
    func fail(_ failureStep: CleanFailureStep, _ failure: GitWorktreeCleanFailure) {
      let log =
        failure.timedOut && failure.log.isEmpty ? localization.string(.gitTimedOut) : failure.log
      finish(.failed(CleanFailure(step: failureStep, log: log)))
    }
    func stopsForOccupancy() -> Bool {
      guard let occupancy = occupancy(request.path) else { return false }
      finish(.failed(CleanFailure(step: .inUse(occupancy), log: "")))
      return true
    }
    let deleteBranch = {
      guard let branch = request.branch, request.deleteBranch else {
        finish(.succeeded(branch: nil, pruned: pruned))
        return
      }
      repo.deleteBranch(name: branch, expectedOid: request.head) { branchFailure in
        if let branchFailure {
          fail(.branch, branchFailure)
          return
        }
        finish(.succeeded(branch: branch, pruned: pruned))
      }
    }
    let remove = {
      guard !stopsForOccupancy() else { return }
      repo.removeWorktree(path: request.path) { failure in
        if let failure {
          fail(.worktree, failure)
          return
        }
        deleteBranch()
      }
    }
    guard !request.worktreeAlreadyRemoved else {
      deleteBranch()
      return
    }
    guard !pruned else {
      remove()
      return
    }
    guard !stopsForOccupancy() else { return }
    repo.worktreeIsClean(at: request.path) { isClean in
      guard isClean else {
        finish(.failed(CleanFailure(step: .dirty, log: "")))
        return
      }
      guard GitWorktreeOperationProbe.detect(worktreeAt: request.path) == .none else {
        finish(.failed(CleanFailure(step: .operationInProgress, log: "")))
        return
      }
      remove()
    }
  }
}
