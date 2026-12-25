import Foundation

extension GitRepo {
  func fetch(
    onProgress: @escaping (String) -> Void, handle: GitRunner.Handle,
    completion: @escaping (GitWriteFailure?) -> Void
  ) {
    let attended = handle.isAttended
    runner.run(
      ["fetch", "--progress"] + (attended ? [] : ["--no-write-fetch-head"]), cwd: root,
      environment: attended ? [:] : GitRunner.unattendedEnvironment, onProgress: onProgress,
      handle: handle
    ) { completion(.ofRemote($0)) }
  }

  func fetch(
    commits: [String], from remote: String, handle: GitRunner.Handle,
    completion: @escaping (GitWriteFailure?) -> Void
  ) {
    guard !commits.isEmpty else { return DispatchQueue.main.async { completion(nil) } }
    runner.run(
      [
        "-c", "fetch.writeCommitGraph=false", "fetch", "--progress", "--no-tags",
        "--no-write-fetch-head", "--no-auto-maintenance",
        "--recurse-submodules=no", "--end-of-options", remote,
      ] + commits, cwd: root, environment: GitRunner.unattendedEnvironment, handle: handle
    ) { completion(.ofRemote($0)) }
  }

  func pull(
    branch: GitStatus.Branch?, onProgress: @escaping (String) -> Void, handle: GitRunner.Handle,
    completion: @escaping (GitWriteFailure?) -> Void
  ) {
    let before = GitWorktreeOperationProbe.detect(worktreeAt: root)
    if case .inProgress(let operation) = before {
      return Self.fail(.operationInProgress(operation), completion)
    }
    if let branch, branch.name == nil { return Self.fail(.detached, completion) }
    if let branch, branch.upstream == nil { return Self.fail(.noUpstream, completion) }
    if let upstream = branch?.upstream, upstream.divergence == nil {
      return Self.fail(.upstreamGone(upstream.name), completion)
    }
    let pull = ["pull", "--progress"]
    runner.run(pull, cwd: root, onProgress: onProgress, handle: handle) { output in
      let failure = GitWriteFailure.ofRemote(output)
      if failure != nil, failure != .cancelled, before == .none,
        case .inProgress(let operation) = GitWorktreeOperationProbe.detect(worktreeAt: self.root)
      {
        completion(.conflicted(operation))
        return
      }
      completion(failure)
    }
  }

  func push(
    branch: GitStatus.Branch?, onProgress: @escaping (String) -> Void, handle: GitRunner.Handle,
    completion: @escaping (GitWriteFailure?) -> Void
  ) {
    func run(_ extra: [String]) {
      runner.run(
        ["push", "--porcelain", "--progress"] + extra, cwd: root, onProgress: onProgress,
        handle: handle
      ) { output in completion(Self.pushFailure(output)) }
    }
    guard let branch, branch.upstream == nil else { return run([]) }
    guard let name = branch.name else { return Self.fail(.detached, completion) }
    pushRemote(ofBranch: name, handle: handle) { remote in
      switch remote {
      case .success(let remote?): run(["-u", remote, "HEAD"])
      case .success(nil): completion(.noPushDestination)
      case .failure(let failure): completion(failure)
      }
    }
  }

  func pushRemote(
    ofBranch name: String, handle: GitRunner.Handle,
    completion: @escaping (Result<String?, GitWriteFailure>) -> Void
  ) {
    let ref = "refs/heads/" + name
    runner.run(
      ["for-each-ref", "--format=%(refname)%00%(push:remotename)", ref], cwd: root, handle: handle
    ) { listed in
      if let failure = GitWriteFailure.of(listed) { return completion(.failure(failure)) }
      let configured = Self.configuredPushRemote(listed.stdoutText, ref: ref)
      if let configured, !configured.isEmpty, configured != "." {
        return completion(.success(configured))
      }
      self.runner.run(["remote"], cwd: self.root, handle: handle) { remotes in
        if let failure = GitWriteFailure.of(remotes) { return completion(.failure(failure)) }
        let origin = GitHubRemoteLedger.Resolved.defaultRemote
        let hasOrigin = remotes.stdoutText.split(separator: "\n").contains { $0 == origin }
        completion(.success(hasOrigin ? origin : nil))
      }
    }
  }

  private static func configuredPushRemote(_ listed: String, ref: String) -> String? {
    for line in listed.split(separator: "\n") {
      let fields = line.split(separator: "\0", omittingEmptySubsequences: false)
      if fields.count == 2, fields[0] == ref { return String(fields[1]) }
    }
    return nil
  }

  static func pushFailure(_ output: GitRunner.Output) -> GitWriteFailure? {
    let failure = GitWriteFailure.ofRemote(output)
    guard case .reason(let reason) = failure else { return failure }
    let refused = output.stdoutText.split(separator: "\n").compactMap { line -> (String, String)? in
      let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
      guard fields.count == 3, fields[0] == "!" else { return nil }
      return (String(fields[1].split(separator: ":").last ?? fields[1]), String(fields[2]))
    }
    let needsIntegration = ["[rejected] (fetch first)", "[rejected] (non-fast-forward)"]
    guard !refused.isEmpty else { return failure }
    if refused.allSatisfy({ needsIntegration.contains($0.1) }) { return .pushRejected }
    return .remoteRefused((refused.map { "\($0.0) \($0.1)" } + [reason]).joined(separator: "\n"))
  }

  private static func fail(
    _ failure: GitWriteFailure, _ completion: @escaping (GitWriteFailure?) -> Void
  ) {
    DispatchQueue.main.async { completion(failure) }
  }
}
