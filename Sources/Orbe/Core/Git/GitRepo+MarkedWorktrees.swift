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
    ) { done in
      self.createBranch(new, handle: handle) { failure in
        if let failure = failure ?? new.mark.createFolder(at: new.path) { return done(failure) }
        self.runWorktreeAdd(
          path: new.path, base: new.branch, newBranch: nil, handle: handle, completion: done)
      }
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
    path: String, mark: GitCreationMark, completion: @escaping (GitWorktreeDiscard) -> Void
  ) {
    let isOccupied = { (try? FileManager.default.attributesOfItem(atPath: path)) != nil }
    GitWorktreeQueue.enter(commonDir, handle: .init()) { leave in
      let finish = {
        leave()
        guard isOccupied() else { return completion(.discarded) }
        completion(mark.isOn(folder: path) ? .failed : .foreign)
      }
      guard mark.isOn(folder: path) || !isOccupied() else { return finish() }
      self.removeUnlocking(path) {
        guard mark.isOn(folder: path) else { return finish() }
        self.removeDetachedFolder(at: path, completion: finish)
      }
    }
  }

  private func removeUnlocking(_ path: String, completion: @escaping () -> Void) {
    runner.run(["worktree", "remove", "-f", "-f", path], cwd: root) { _ in completion() }
  }

  private func removeDetachedFolder(at path: String, completion: @escaping () -> Void) {
    worktrees { worktrees in
      let folder = GitWorktreeRoot.normalizedPath(path)
      guard worktrees.contains(where: { GitWorktreeRoot.normalizedPath($0.path) == folder }) else {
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
