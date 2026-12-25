import Foundation

enum GitRemoteBranchFetch: Equatable {
  case tracked
  case untracked
  case failed(GitFailure)
}

extension GitRepo {
  func worktrees(completion: @escaping ([GitWorktree]) -> Void) {
    runner.run(["worktree", "list"] + WorktreeParser.listOptions, cwd: root) { output in
      completion(output.isSuccess ? WorktreeParser.parse(output.stdoutText) : [])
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

  func remoteBranches(completion: @escaping ([GitBranch]) -> Void) {
    runner.run(
      [
        "for-each-ref", "refs/remotes", "--sort=-committerdate",
        "--format=\(BranchParser.remoteFormat)",
      ], cwd: root
    ) { output in
      completion(output.isSuccess ? BranchParser.parseRemote(output.stdoutText) : [])
    }
  }

  func fetchPrune(completion: @escaping (Bool) -> Void) {
    let args = ["fetch", "--progress", "--prune", "--no-write-fetch-head", "origin"]
    runner.run(args, cwd: root) { output in
      completion(output.isSuccess)
    }
  }

  func fetchRemoteBranch(
    remote: String, branch: String, completion: @escaping (GitRemoteBranchFetch) -> Void
  ) {
    let args = [
      "fetch", "--progress", "--no-tags", "--no-write-fetch-head", remote, "refs/heads/\(branch)",
    ]
    runner.run(args, cwd: root) { output in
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
      ["symbolic-ref", "--short", "refs/remotes/origin/HEAD"], cwd: root
    ) { output in
      let name = output.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
      completion(output.isSuccess && !name.isEmpty ? name : "main")
    }
  }

  func originIsGitHub(completion: @escaping (Bool) -> Void) {
    runner.run(["remote", "get-url", "origin"], cwd: root) { output in
      completion(output.isSuccess && GitHubRepoName.isGitHub(remoteURL: output.stdoutText))
    }
  }

  func remotes(completion: @escaping ([String: String]?) -> Void) {
    runner.run(["remote"], cwd: root) { listed in
      guard listed.isSuccess else { return completion(nil) }
      let names = listed.stdoutText.split(separator: "\n").map(String.init)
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
    path: String, base: String, newBranch: GitNewBranch?,
    completion: @escaping (GitFailure?) -> Void
  ) {
    var args = ["worktree", "add"]
    if let newBranch {
      args += ["-b", newBranch.name, newBranch.tracksBase ? "--track" : "--no-track"]
    }
    args += [path, base]
    runner.run(args, cwd: root) { output in
      guard !output.isSuccess else {
        completion(nil)
        return
      }
      if output.timedOut, output.exited, GitRepo.worktreeIsPresent(at: path) {
        completion(nil)
        return
      }
      completion(GitRepo.failure(from: output))
    }
  }

  private static func worktreeIsPresent(at path: String) -> Bool {
    FileManager.default.fileExists(atPath: (path as NSString).appendingPathComponent(".git"))
  }

  private static func failure(from output: GitRunner.Output) -> GitFailure {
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
