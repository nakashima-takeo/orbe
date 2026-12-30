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
      delete(
        request, waiting: token.waiting, begin: { progress(.started(path: request.path)) },
        finish: { outcome in
          guard let outcome else { return completion() }
          progress(.finished(path: request.path, outcome: outcome))
          step(index + 1)
        })
    }
    step(0)
  }

  private func delete(
    _ request: CleanDeleteRequest, waiting: GitRunner.Handle, begin: @escaping () -> Void,
    finish: @escaping (CleanOutcome?) -> Void
  ) {
    guard !request.worktreeAlreadyRemoved else {
      begin()
      return deleteBranch(request, pruned: hasLostWorktree(request), finish: finish)
    }
    var pruned = false
    repo.removeWorktree(
      path: request.path, waiting: waiting,
      unless: { lease, verdict in
        begin()
        check(request, holding: lease) { failure in
          pruned = hasLostWorktree(request)
          verdict(failure)
        }
      },
      completion: { removal in
        switch removal {
        case .removed: deleteBranch(request, pruned: pruned, finish: finish)
        case .cancelled: finish(nil)
        case .refused(let failure): finish(.failed(failure))
        case .failed(let failure): finish(.failed(cleanFailure(.worktree, failure)))
        }
      })
  }

  private func hasLostWorktree(_ request: CleanDeleteRequest) -> Bool {
    prunablePaths.contains(request.path) && !GitRepo.worktreeIsPresent(at: request.path)
  }

  private func check(
    _ request: CleanDeleteRequest, holding lease: GitWorktreeQueue.Lease,
    verdict: @escaping (CleanFailure?) -> Void
  ) {
    let isLost = hasLostWorktree(request)
    func checkOccupancy() -> CleanFailure? {
      occupancy(request.path).map { CleanFailure(step: .inUse($0), log: "") }
    }
    func settle() {
      repo.linkedWorktreeOperations(at: [request.path], holding: lease) { states in
        if let failure = checkOccupancy() { return verdict(failure) }
        guard hasLostWorktree(request) == isLost else {
          return check(request, holding: lease, verdict: verdict)
        }
        switch states[request.path] ?? .unknown {
        case .none: verdict(nil)
        case .inProgress(let operation):
          guard isLost, request.operation == .inProgress(operation) else {
            return verdict(CleanFailure(step: .operationInProgress, log: ""))
          }
          verdict(nil)
        case .unknown:
          verdict(CleanFailure(step: .worktree, log: localization.string(.worktreeCleanUnverified)))
        }
      }
    }
    func checkInnerWorktrees() {
      repo.worktrees(holding: lease) { worktrees in
        let inner = WorktreeCleanClassifier.innerWorktrees(among: worktrees)[request.path]
        guard let inner, inner.isSubset(of: request.innerWorktrees) else {
          return verdict(CleanFailure(step: .innerWorktrees(inner?.count), log: ""))
        }
        findUnclean(worktrees.filter { inner.contains($0.path) }) { paths in
          guard paths.isEmpty else {
            let names = paths.map {
              GitWorktreeRoot.relativePath(of: $0, from: request.path) ?? $0
            }
            return verdict(CleanFailure(step: .innerDirty, log: names.joined(separator: ", ")))
          }
          settle()
        }
      }
    }
    func checkCommits() {
      repo.unpushedSubmoduleCommitCount(at: request.path, holding: lease) { count in
        guard let count, count <= request.submoduleCommits ?? 0 else {
          return verdict(CleanFailure(step: .submoduleCommits(count), log: ""))
        }
        repo.unreferencedCommitCount(at: request.path, holding: lease) { count in
          guard let count, count <= request.unreferencedCommits ?? 0 else {
            return verdict(CleanFailure(step: .unreferencedCommits(count), log: ""))
          }
          if isLost { settle() } else { checkInnerWorktrees() }
        }
      }
    }
    if let failure = checkOccupancy() { return verdict(failure) }
    guard !isLost else { return checkCommits() }
    repo.worktreeIsClean(at: request.path) { isClean in
      guard isClean else { return verdict(CleanFailure(step: .dirty, log: "")) }
      checkCommits()
    }
  }

  private func findUnclean(
    _ worktrees: [GitWorktree], completion: @escaping ([String]) -> Void
  ) {
    var clean: Set<String> = []
    let group = DispatchGroup()
    for worktree in worktrees
    where worktree.lockReason == nil
      && GitWorktreeOperationProbe.detect(worktreeAt: worktree.path) == .none
    {
      group.enter()
      repo.worktreeIsClean(at: worktree.path) { isClean in
        if isClean { clean.insert(worktree.path) }
        group.leave()
      }
    }
    group.notify(queue: .main) {
      completion(worktrees.map(\.path).filter { !clean.contains($0) })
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
