import Foundation

struct GitMarkedWorktree {
  enum BranchSource {
    case existing
    case new(commit: String, upstream: GitRemoteBranchRef?)
  }

  let path: String
  let branch: String
  let source: BranchSource
  let mainWorktree: String
  let mark: GitCreationMark
  var environment: [String: String] = [:]
  var keepsWorktreeWhenHookTimesOut = false
  var isInUse: () -> Bool = { false }
}

extension GitMarkedWorktree {
  init(path: String, branch: String, commit: String, mainWorktree: String, mark: GitCreationMark) {
    self.init(
      path: path, branch: branch, source: .new(commit: commit, upstream: nil),
      mainWorktree: mainWorktree, mark: mark)
  }

  fileprivate func isFatal(_ failure: GitFailure) -> Bool {
    if case .hookTimedOut = failure { return !keepsWorktreeWhenHookTimesOut }
    return true
  }
}

private struct UnfinishedWorktree {
  let path: String
  let mark: GitCreationMark
  let gitHasWritten: Bool
  let isInUse: () -> Bool
}

enum GitWorktreeDiscard {
  case discarded
  case foreign
  case failed
}

enum GitUnusedBranchDeletion {
  enum Obstacle {
    case foreign
    case uncountableCommits
    case commits(Int)
    case unreadableWorktrees
    case checkedOut(path: String)
    case failed(GitWorktreeCleanFailure)
  }

  case deleted
  case kept(Obstacle)
}

enum GitMarkedWorktreeFailure<Rejection> {
  case cancelled
  case failed(GitFailure)
  case rejected(Rejection)
}

extension GitMarkedWorktreeFailure: Equatable where Rejection: Equatable {}

struct GitMarkedWorktreeAbort<Rejection> {
  let failure: GitMarkedWorktreeFailure<Rejection>
  let folderDiscard: GitWorktreeDiscard
  let lease: GitWorktreeQueue.Lease
}

enum GitMarkedWorktreeResult<Failure> {
  case added
  case cancelledBeforeEnter
  case aborted(Failure)
}

extension GitRepo {
  func addWorktree<Rejection, Failure>(
    _ new: GitMarkedWorktree, handle: GitRunner.Handle,
    validate: @escaping () -> Rejection?,
    onAbort: @escaping (GitMarkedWorktreeAbort<Rejection>, @escaping (Failure) -> Void) -> Void,
    completion: @escaping (GitMarkedWorktreeResult<Failure>) -> Void
  ) {
    GitWorktreeQueue.enter(worktreeQueueKey, at: new.path, handle: handle) { lease, leave in
      guard let lease, !handle.isCancelled else {
        leave()
        return completion(.cancelledBeforeEnter)
      }
      func abort(_ failure: GitMarkedWorktreeFailure<Rejection>, _ folder: GitWorktreeDiscard) {
        onAbort(GitMarkedWorktreeAbort(failure: failure, folderDiscard: folder, lease: lease)) {
          leave()
          completion(.aborted($0))
        }
      }
      self.write(new, holding: lease, handle: handle, validate: validate) { failure, made in
        guard let failure else {
          leave()
          return completion(.added)
        }
        guard made else {
          return abort(failure, Self.isOccupied(new.path) ? .foreign : .discarded)
        }
        let unfinished = UnfinishedWorktree(
          path: new.path, mark: new.mark, gitHasWritten: false, isInUse: new.isInUse)
        self.remove(unfinished, holding: lease) { abort(failure, $0) }
      }
    }
  }

  private func write<Rejection>(
    _ new: GitMarkedWorktree, holding lease: GitWorktreeQueue.Lease, handle: GitRunner.Handle,
    validate: @escaping () -> Rejection?,
    completion: @escaping (GitMarkedWorktreeFailure<Rejection>?, _ folderCreated: Bool) -> Void
  ) {
    checkWorktreeDestination(at: new.path, holding: lease, handle: handle) { destination in
      if handle.isCancelled { return completion(.cancelled, false) }
      if case .failure(let failure) = destination { return completion(.failed(failure), false) }
      let exclusion = GitWorktreeExclude.entry(
        worktreePath: new.path, worktreeRoot: new.mainWorktree,
        parentIsNew: !FileManager.default.fileExists(
          atPath: (new.path as NSString).deletingLastPathComponent))
      self.prepareBranch(new, handle: handle) { failure in
        if handle.isCancelled { return completion(.cancelled, false) }
        if let failure = failure ?? new.mark.createFolder(at: new.path) {
          return completion(.failed(failure), false)
        }
        self.runWorktreeAdd(
          path: new.path, base: new.branch, newBranch: nil, environment: new.environment,
          handle: handle
        ) { failure in
          if handle.isCancelled { return completion(.cancelled, true) }
          if let failure, new.isFatal(failure) { return completion(.failed(failure), true) }
          if let rejection = validate() { return completion(.rejected(rejection), true) }
          self.applyWorktreeExclude(exclusion, worktreeRoot: new.mainWorktree, handle: handle) {
            completion(handle.isCancelled ? .cancelled : nil, true)
          }
        }
      }
    }
  }

  private func prepareBranch(
    _ new: GitMarkedWorktree, handle: GitRunner.Handle,
    completion: @escaping (GitFailure?) -> Void
  ) {
    guard case .new(let commit, let upstream) = new.source else { return completion(nil) }
    createBranch(new.branch, at: commit, mark: new.mark, handle: handle) { failure in
      guard failure == nil, let upstream else { return completion(failure) }
      self.runner.run(
        ["branch", "--set-upstream-to=refs/remotes/\(upstream.name)", "--", new.branch],
        cwd: self.root, handle: handle
      ) { completion($0.isSuccess ? nil : GitRepo.failure(from: $0)) }
    }
  }

  private func createBranch(
    _ branch: String, at commit: String, mark: GitCreationMark, handle: GitRunner.Handle,
    completion: @escaping (GitFailure?) -> Void
  ) {
    let ref = "refs/heads/\(branch)"
    let args = ["update-ref", "--create-reflog", "-m", mark.reflogMessage, ref, commit, ""]
    runner.run(args, cwd: root, handle: handle) { output in
      guard !output.isSuccess else { return completion(nil) }
      let failure = GitRepo.failure(from: output)
      guard case .reason = failure else { return completion(failure) }
      self.runner.run(["show-ref", "--verify", "--quiet", ref], cwd: self.root, handle: handle) {
        completion($0.isSuccess ? .reason("a branch named '\(branch)' already exists") : failure)
      }
    }
  }

  func discardBranch(
    of new: GitMarkedWorktree, holding lease: GitWorktreeQueue.Lease? = nil,
    completion: @escaping (GitUnusedBranchDeletion) -> Void
  ) {
    guard case .new(let commit, let upstream) = new.source else {
      return completion(.kept(.foreign))
    }
    deleteUnusedBranch(new.branch, mark: new.mark, since: commit, holding: lease) { deletion in
      guard case .deleted = deletion, upstream != nil else { return completion(deletion) }
      self.runner.run(["config", "--remove-section", "branch.\(new.branch)"], cwd: self.root) { _ in
        completion(deletion)
      }
    }
  }

  func deleteUnusedBranch(
    _ branch: String, mark: GitCreationMark, since start: String,
    holding lease: GitWorktreeQueue.Lease? = nil,
    completion: @escaping (GitUnusedBranchDeletion) -> Void
  ) {
    commit(of: "refs/heads/\(branch)") { tip in
      guard let tip else { return completion(.deleted) }
      self.hasMark(mark, onBranch: branch) { isMarked in
        guard isMarked else { return completion(.kept(.foreign)) }
        self.commitCount(ofBranch: branch, since: start) { added in
          guard let added else { return completion(.kept(.uncountableCommits)) }
          guard added == 0 else { return completion(.kept(.commits(added))) }
          self.worktrees(holding: lease) { worktrees in
            guard !worktrees.isEmpty else { return completion(.kept(.unreadableWorktrees)) }
            if let user = worktrees.first(where: { $0.branch == branch }) {
              return completion(.kept(.checkedOut(path: user.path)))
            }
            self.deleteBranch(name: branch, expectedOid: tip) { failure in
              completion(failure.map { .kept(.failed($0)) } ?? .deleted)
            }
          }
        }
      }
    }
  }

  func hasMark(
    _ mark: GitCreationMark, onBranch branch: String, completion: @escaping (Bool) -> Void
  ) {
    runner.run(
      ["reflog", "show", "--format=%gs", "refs/heads/\(branch)", "--"], cwd: root
    ) { output in
      let oldest = output.stdoutText.split(separator: "\n").last.map(String.init)
      completion(output.isSuccess && oldest == mark.reflogMessage)
    }
  }

  func discardWorktree(
    path: String, mark: GitCreationMark, gitHasWritten: Bool,
    isInUse: @escaping () -> Bool = { false }, holding lease: GitWorktreeQueue.Lease? = nil,
    completion: @escaping (GitWorktreeDiscard) -> Void
  ) {
    let unfinished = UnfinishedWorktree(
      path: path, mark: mark, gitHasWritten: gitHasWritten, isInUse: isInUse)
    let discard = {
      GitWorktreeQueue.enter(
        self.worktreeQueueKey, at: path, holding: lease
      ) { activeLease, leave in
        guard let activeLease else {
          leave()
          return completion(.failed)
        }
        self.remove(unfinished, holding: activeLease) { result in
          leave()
          completion(result)
        }
      }
    }
    guard !mark.isOn(folder: path) else { return discard() }
    isRegistered(path, holding: lease) { isRegistered in
      guard isRegistered == false else { return discard() }
      completion(Self.isOccupied(path) ? .foreign : .discarded)
    }
  }

  private func remove(
    _ unfinished: UnfinishedWorktree, holding lease: GitWorktreeQueue.Lease,
    completion: @escaping (GitWorktreeDiscard) -> Void
  ) {
    let (path, mark) = (unfinished.path, unfinished.mark)
    let finish = {
      guard Self.isOccupied(path) else { return completion(.discarded) }
      completion(mark.isOn(folder: path) ? .failed : .foreign)
    }
    guard mark.isOn(folder: path) ? !unfinished.isInUse() : !Self.isOccupied(path) else {
      return finish()
    }
    removeUnlocking(path) {
      guard mark.isOn(folder: path) else { return finish() }
      self.removeDetachedFolder(
        at: path, gitHasWritten: unfinished.gitHasWritten, holding: lease, completion: finish)
    }
  }

  private static func isOccupied(_ path: String) -> Bool {
    (try? FileManager.default.attributesOfItem(atPath: path)) != nil
  }

  private func isRegistered(
    _ path: String, holding lease: GitWorktreeQueue.Lease?, completion: @escaping (Bool?) -> Void
  ) {
    worktrees(holding: lease) { worktrees in
      let folder = GitWorktreeRoot.normalizedPath(evenIfMissing: path)
      completion(
        worktrees.isEmpty
          ? nil
          : worktrees.contains {
            GitWorktreeRoot.normalizedPath(evenIfMissing: $0.path) == folder
          })
    }
  }

  private func removeUnlocking(_ path: String, completion: @escaping () -> Void) {
    runner.run(
      ["worktree", "remove", "-f", "-f", path], cwd: root, stopsWhenSilent: false
    ) { _ in completion() }
  }

  private func removeDetachedFolder(
    at path: String, gitHasWritten: Bool, holding lease: GitWorktreeQueue.Lease,
    completion: @escaping () -> Void
  ) {
    isRegistered(path, holding: lease) { isRegistered in
      guard gitHasWritten || isRegistered == true else {
        rmdir(path)
        return completion()
      }
      DispatchQueue.global(qos: .utility).async {
        try? FileManager.default.removeItem(atPath: path)
        DispatchQueue.main.async { self.removeUnlocking(path, completion: completion) }
      }
    }
  }
}
