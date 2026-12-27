import Foundation

enum GitRemoteBranchFetch: Equatable {
  case tracked
  case untracked
  case failed(GitFailure)
}

enum GitWorktreeCreation<Outcome> {
  case cancelled
  case finished(Outcome)
}

extension GitRepo {
  var mainWorktree: String {
    let common =
      realpath(commonDir, nil).map { ptr in
        defer { free(ptr) }
        return String(cString: ptr)
      } ?? (commonDir as NSString).standardizingPath
    return (common as NSString).lastPathComponent == ".git"
      ? (common as NSString).deletingLastPathComponent
      : common
  }

  func worktrees(
    holding lease: GitWorktreeQueue.Lease? = nil,
    handle: GitRunner.Handle = .init(),
    completion: @escaping ([GitWorktree]) -> Void
  ) {
    let args = ["worktree", "list"] + WorktreeParser.listOptions
    GitWorktreeQueue.read(worktreeQueueKey, handle: handle, holding: lease) { acquired, leave in
      guard acquired, !handle.isCancelled else {
        leave()
        return completion([])
      }
      self.runner.run(args, cwd: self.root, handle: handle) { output in
        leave()
        completion(output.isSuccess ? WorktreeParser.parse(output.stdoutText) : [])
      }
    }
  }

  func localBranches(completion: @escaping ([GitBranch]) -> Void) {
    runner.run(
      [
        "for-each-ref", "refs/heads", "--sort=-committerdate",
        "--format=\(BranchParser.localFormat)",
      ], cwd: root
    ) { output in
      completion(output.isSuccess ? BranchParser.parseLocal(output.stdoutText) : [])
    }
  }

  func fastForwardBranch(
    name: String, upstream: GitUpstream, completion: @escaping (GitRefreshFailure?) -> Void
  ) {
    let local = "refs/heads/\(name)"
    runner.run(
      ["fetch", "--progress", "--no-write-fetch-head", upstream.remote, upstream.remoteRef],
      cwd: root
    ) { fetched in
      guard fetched.isSuccess else {
        completion(.fetch(GitRepo.failure(from: fetched)))
        return
      }
      let args = ["merge-base", "--is-ancestor", local, upstream.ref]
      self.runner.run(args, cwd: self.root) { ancestry in
        if ancestry.exited, ancestry.status == 1 {
          completion(.fastForward(nil))
          return
        }
        guard ancestry.isSuccess else {
          completion(.fastForward(GitRepo.failure(from: ancestry)))
          return
        }
        self.runner.run(
          ["fetch", "--no-write-fetch-head", ".", "\(upstream.ref):\(local)"], cwd: self.root
        ) { advanced in
          completion(advanced.isSuccess ? nil : .fastForward(GitRepo.failure(from: advanced)))
        }
      }
    }
  }

  func remoteBranches(completion: @escaping ([GitRemoteBranch]) -> Void) {
    let group = DispatchGroup()
    var raw: String?
    var names: [String]?
    group.enter()
    runner.run(
      [
        "for-each-ref", "refs/remotes", "--sort=-committerdate",
        "--format=\(BranchParser.remoteFormat)",
      ], cwd: root
    ) { output in
      if output.isSuccess { raw = output.stdoutText }
      group.leave()
    }
    group.enter()
    remoteNames {
      names = $0
      group.leave()
    }
    group.notify(queue: .main) {
      guard let raw, let names else { return completion([]) }
      completion(BranchParser.parseRemote(raw, remotes: names))
    }
  }

  func fetchPrune(completion: @escaping (Bool) -> Void) {
    let args = ["fetch", "--progress", "--prune", "--no-write-fetch-head", "origin"]
    runner.run(args, cwd: root) { output in
      completion(output.isSuccess)
    }
  }

  func fetchRemoteBranch(
    remote: String, branch: String, environment: [String: String] = [:],
    handle: GitRunner.Handle = .init(), completion: @escaping (GitRemoteBranchFetch) -> Void
  ) {
    let args = [
      "fetch", "--progress", "--no-tags", "--no-write-fetch-head", "--end-of-options", remote,
      "refs/heads/\(branch)",
    ]
    runner.run(args, cwd: root, environment: environment, handle: handle) { output in
      guard output.isSuccess else { return completion(.failed(GitRepo.failure(from: output))) }
      let tracking = "refs/remotes/\(remote)/\(branch)"
      self.runner.run(["rev-parse", "--verify", "--quiet", tracking], cwd: self.root) { verified in
        let missing = verified.ending == .completed && verified.status == 1
        completion(missing ? .untracked : .tracked)
      }
    }
  }

  func defaultBranch(completion: @escaping (String) -> Void) {
    runner.run(
      ["symbolic-ref", "--quiet", "refs/remotes/origin/HEAD"], cwd: root
    ) { output in
      let ref = output.stdoutText.trimmingCharacters(in: .newlines)
      if output.isSuccess,
        let branch = GitRemoteBranchRef.droppingPrefix("refs/remotes/origin/", from: ref),
        !branch.isEmpty
      {
        completion("origin/\(branch)")
      } else {
        completion("main")
      }
    }
  }

  func originIsGitHub(completion: @escaping (Bool) -> Void) {
    runner.run(["remote", "get-url", "origin"], cwd: root) { output in
      completion(output.isSuccess && GitHubRepoName.isGitHub(remoteURL: output.stdoutText))
    }
  }

  func remotes(completion: @escaping ([String: String]?) -> Void) {
    remoteNames { names in
      guard let names else { return completion(nil) }
      var urls: [String: String] = [:]
      var unreadable = false
      let group = DispatchGroup()
      for name in names {
        group.enter()
        self.runner.run(["remote", "get-url", "--", name], cwd: self.root) { output in
          let url = output.stdoutText.trimmingCharacters(in: .newlines)
          if output.isSuccess, !url.isEmpty { urls[name] = url } else { unreadable = true }
          group.leave()
        }
      }
      group.notify(queue: .main) { completion(unreadable ? nil : urls) }
    }
  }

  func remoteNames(completion: @escaping ([String]?) -> Void) {
    runner.run(["remote"], cwd: root) { output in
      completion(
        output.isSuccess ? output.stdoutText.split(separator: "\n").map(String.init) : nil)
    }
  }

  func pushDefaultRemote(completion: @escaping (String?) -> Void) {
    runner.run(["config", "--get", "remote.pushDefault"], cwd: root) { output in
      let name = output.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
      completion(output.isSuccess && !name.isEmpty ? name : nil)
    }
  }

  static func clone(
    url: String, dest: String, runner: GitRunner = .shared,
    completion: @escaping (GitFailure?) -> Void
  ) {
    let parent = (dest as NSString).deletingLastPathComponent
    let args = ["clone", "--progress", "--", url, dest]
    runner.run(args, cwd: parent) { output in
      guard !output.isSuccess else {
        completion(nil)
        return
      }
      completion(failure(from: output))
    }
  }

  static func checkBranchName(
    _ name: String, cwd: String, runner: GitRunner = .shared,
    completion: @escaping (Bool) -> Void
  ) {
    runner.run(["check-ref-format", "--branch", name], cwd: cwd) {
      completion($0.isSuccess && $0.stdoutText.trimmingCharacters(in: .newlines) == name)
    }
  }

  func addWorktree(
    path: String, base: String, newBranch: GitNewBranch?, mainWorktree: String,
    completion: @escaping (GitFailure?) -> Void
  ) {
    createWorktree(
      at: (path, mainWorktree), handle: .init(),
      by: { _, done in
        self.runWorktreeAdd(path: path, base: base, newBranch: newBranch, handle: .init()) {
          if case .hookTimedOut = $0 { done(nil) } else { done($0) }
        }
      },
      settle: { failure, _, finish in finish(failure) },
      completion: { (result: GitWorktreeCreation<GitFailure?>) in
        switch result {
        case .cancelled: completion(.reason(""))
        case .finished(let failure): completion(failure)
        }
      })
  }

  func createWorktree<Outcome>(
    at target: (path: String, mainWorktree: String), handle: GitRunner.Handle,
    by create:
      @escaping (_ lease: GitWorktreeQueue.Lease, _ done: @escaping (GitFailure?) -> Void)
      -> Void,
    settle:
      @escaping (
        _ failure: GitFailure?, _ lease: GitWorktreeQueue.Lease,
        _ finish: @escaping (Outcome) -> Void
      ) -> Void,
    completion: @escaping (GitWorktreeCreation<Outcome>) -> Void
  ) {
    GitWorktreeQueue.enter(worktreeQueueKey, handle: handle) { lease, leave in
      guard let lease, !handle.isCancelled else {
        leave()
        return completion(.cancelled)
      }
      let exclusion = GitWorktreeExclude.entry(
        worktreePath: target.path, worktreeRoot: target.mainWorktree,
        parentIsNew: !FileManager.default.fileExists(
          atPath: (target.path as NSString).deletingLastPathComponent))
      create(lease) { failure in
        let finish = {
          settle(failure, lease) { outcome in
            leave()
            completion(.finished(outcome))
          }
        }
        guard failure == nil, !handle.isCancelled else { return finish() }
        self.applyWorktreeExclude(exclusion, worktreeRoot: target.mainWorktree, handle: handle) {
          finish()
        }
      }
    }
  }

  func runWorktreeAdd(
    path: String, base: String, newBranch: GitNewBranch?, handle: GitRunner.Handle,
    completion: @escaping (GitFailure?) -> Void
  ) {
    if let newBranch, newBranch.name.utf8.first == UInt8(ascii: "-") {
      return completion(.reason("invalid branch name: \(newBranch.name)"))
    }
    var args = ["worktree", "add"]
    if let newBranch {
      args += ["-b", newBranch.name, newBranch.tracksBase ? "--track" : "--no-track"]
    }
    args += ["--", path, base]
    let wasIntact = GitWorktreeCondition(ofWorktreeAt: path) == .intact
    runner.run(args, cwd: root, handle: handle) { output in
      guard !output.isSuccess else {
        completion(nil)
        return
      }
      if output.timedOut, output.exited, GitRepo.worktreeIsPresent(at: path) {
        return completion(.hookTimedOut("post-checkout"))
      }
      if output.ending == .completed, !wasIntact,
        GitWorktreeCondition(ofWorktreeAt: path) == .intact
      {
        return completion(
          .hook(
            "post-checkout", status: output.status,
            output: GitRepo.hookOutput(ofWorktreeAdd: output.stderrText)))
      }
      completion(GitRepo.failure(from: output))
    }
  }

  private static func hookOutput(ofWorktreeAdd stderr: String) -> String {
    let own = ["Preparing worktree (", "Updating files:", "Filtering content:"]
    let lines = stderr.split(whereSeparator: \.isNewline)
      .filter { line in !own.contains(where: line.hasPrefix) }
    return lines.isEmpty ? "" : essentialFailureReason(lines.joined(separator: "\n"))
  }

  static func worktreeIsPresent(at path: String) -> Bool {
    FileManager.default.fileExists(atPath: (path as NSString).appendingPathComponent(".git"))
  }

  static func failure(from output: GitRunner.Output) -> GitFailure {
    output.timedOut ? .timedOut : .reason(failureReason(of: output))
  }

  static func failureReason(of output: GitRunner.Output) -> String {
    let stderr = output.stderrText
    guard stderr.allSatisfy(\.isWhitespace) else { return essentialFailureReason(stderr) }
    return essentialFailureReason(output.stdoutText)
  }

  static func essentialFailureReason(_ text: String) -> String {
    let lines =
      text
      .split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r" })
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
    let reasons = lines.filter { $0.contains("fatal:") || $0.contains("error:") }
    if !reasons.isEmpty { return reasons.joined(separator: "\n") }
    return lines.last ?? text
  }
}
