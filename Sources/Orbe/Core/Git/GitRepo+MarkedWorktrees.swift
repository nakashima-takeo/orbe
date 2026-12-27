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
    createWorktree(
      at: new.path, mainWorktree: new.mainWorktree, handle: handle, completion: completion
    ) { lease, done in
      self.populateMarkedWorktree(new, handle: handle) { failure in
        guard let failure else { return done(nil) }
        self.removeUnfinished(
          new.path, mark: new.mark, gitHasWritten: false, holding: lease
        ) { _ in done(failure) }
      }
    }
  }

  func populateMarkedWorktree(
    _ new: GitMarkedWorktree, handle: GitRunner.Handle,
    completion: @escaping (GitFailure?) -> Void
  ) {
    createBranch(new, handle: handle) { failure in
      if let failure = failure ?? new.mark.createFolder(at: new.path) { return completion(failure) }
      self.runWorktreeAdd(
        path: new.path, base: new.branch, newBranch: nil, handle: handle, completion: completion)
    }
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
    if let lease {
      precondition(lease.repository == GitWorktreeRoot.normalizedPath(commonDir))
      guard !mark.isOn(folder: path) else {
        return removeUnfinished(
          path, mark: mark, gitHasWritten: gitHasWritten, holding: lease, completion: completion)
      }
      isRegistered(path, holding: lease) { isRegistered in
        guard isRegistered == false else {
          return self.removeUnfinished(
            path, mark: mark, gitHasWritten: gitHasWritten, holding: lease, completion: completion)
        }
        completion(Self.isOccupied(path) ? .foreign : .discarded)
      }
      return
    }
    let discard = {
      GitWorktreeQueue.enter(self.commonDir, handle: .init()) { lease, leave in
        guard let lease else {
          leave()
          return completion(.failed)
        }
        self.removeUnfinished(
          path, mark: mark, gitHasWritten: gitHasWritten, holding: lease
        ) { result in
          leave()
          completion(result)
        }
      }
    }
    guard !mark.isOn(folder: path) else { return discard() }
    isRegistered(path, holding: nil) { isRegistered in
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
