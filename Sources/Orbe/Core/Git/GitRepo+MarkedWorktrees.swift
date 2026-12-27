import Foundation

struct GitMarkedWorktree {
  let path: String
  let branch: String
  let commit: String
  let mainWorktree: String
  let mark: GitCreationMark
}

enum GitWorktreeDiscard {
  case discarded
  case foreign
  case failed
}

extension GitRepo {
  func addWorktree(
    _ new: GitMarkedWorktree, handle: GitRunner.Handle,
    completion: @escaping (GitFailure?) -> Void
  ) {
    addWorktree(
      new, handle: handle,
      settle: { failure, _, finish in finish(failure) },
      completion: { (result: GitWorktreeCreation<GitFailure?>) in
        switch result {
        case .cancelled: completion(.reason(""))
        case .finished(let failure): completion(failure)
        }
      })
  }

  func addWorktree<Outcome>(
    _ new: GitMarkedWorktree, handle: GitRunner.Handle,
    settle:
      @escaping (
        _ failure: GitFailure?, _ lease: GitWorktreeQueue.Lease,
        _ finish: @escaping (Outcome) -> Void
      ) -> Void,
    completion: @escaping (GitWorktreeCreation<Outcome>) -> Void
  ) {
    createWorktree(
      at: (new.path, new.mainWorktree), handle: handle,
      by: { lease, done in
        self.createBranch(new, handle: handle) { failure in
          if let failure { return done(failure) }
          guard !handle.isCancelled else { return done(.reason("")) }
          if let failure = new.mark.createFolder(at: new.path) { return done(failure) }
          self.runWorktreeAdd(
            path: new.path, base: new.branch, newBranch: nil, handle: handle
          ) { failure in
            guard let failure else { return done(nil) }
            self.removeUnfinished(
              new.path, mark: new.mark, gitHasWritten: false, holding: lease
            ) { _ in done(failure) }
          }
        }
      },
      settle: settle,
      completion: completion)
  }

  private func createBranch(
    _ new: GitMarkedWorktree, handle: GitRunner.Handle,
    completion: @escaping (GitFailure?) -> Void
  ) {
    let ref = "refs/heads/\(new.branch)"
    let args = ["update-ref", "--create-reflog", "-m", new.mark.reflogMessage, ref, new.commit, ""]
    runner.run(args, cwd: root, handle: handle) { output in
      guard !output.isSuccess else { return completion(nil) }
      let failure = GitRepo.failure(from: output)
      guard case .reason = failure else { return completion(failure) }
      self.runner.run(["show-ref", "--verify", "--quiet", ref], cwd: self.root, handle: handle) {
        completion(
          $0.isSuccess ? .reason("a branch named '\(new.branch)' already exists") : failure)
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
    holding lease: GitWorktreeQueue.Lease? = nil,
    completion: @escaping (GitWorktreeDiscard) -> Void
  ) {
    let discard = {
      GitWorktreeQueue.enter(self.worktreeQueueKey, holding: lease) { activeLease, leave in
        guard let activeLease else {
          leave()
          return completion(.failed)
        }
        self.removeUnfinished(
          path, mark: mark, gitHasWritten: gitHasWritten, holding: activeLease
        ) { result in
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

  private func removeUnfinished(
    _ path: String, mark: GitCreationMark, gitHasWritten: Bool,
    holding lease: GitWorktreeQueue.Lease,
    completion: @escaping (GitWorktreeDiscard) -> Void
  ) {
    let finish = {
      guard Self.isOccupied(path) else { return completion(.discarded) }
      completion(mark.isOn(folder: path) ? .failed : .foreign)
    }
    guard mark.isOn(folder: path) || !Self.isOccupied(path) else { return finish() }
    removeUnlocking(path) {
      guard mark.isOn(folder: path) else { return finish() }
      self.removeDetachedFolder(
        at: path, gitHasWritten: gitHasWritten, holding: lease, completion: finish)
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
