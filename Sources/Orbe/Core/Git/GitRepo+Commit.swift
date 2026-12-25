import Foundation

enum GitSeenHead: Equatable {
  case at(String?, undone: Int)
  case movedByOwnWrite
}

struct GitCommitContent: Equatable {
  let head: GitSeenHead
  let staged: [String: GitStatus.IndexVersion]
  let unknown: Set<String>
  let stagingFirst: [GitStatus.Row]

  func matches(_ differing: [String: GitStatus.IndexVersion]) -> Bool {
    staged.allSatisfy { differing[$0.key] == $0.value }
      && differing.keys.allSatisfy { staged[$0] != nil || unknown.contains($0) }
  }
}

enum GitCommitOutcome: Equatable {
  case committed
  case failed(GitWriteFailure, stagedFirst: Bool)

  init(_ failure: GitWriteFailure?, stagedFirst: Bool) {
    self = failure.map { .failed($0, stagedFirst: stagedFirst) } ?? .committed
  }

  var failure: GitWriteFailure? {
    if case .failed(let failure, _) = self { return failure }
    return nil
  }
}

extension GitRepo {
  func commit(
    message: String, content: GitCommitContent, amend: Bool, handle: GitRunner.Handle,
    completion: @escaping (GitCommitOutcome) -> Void
  ) {
    let write = {
      self.stageAndCommit(
        message: message, content: content, amend: amend, handle: handle, completion: completion)
    }
    guard amend else { return write() }
    unlessHeadIsPushed(
      handle: handle, { completion(GitCommitOutcome($0, stagedFirst: false)) }, then: write)
  }

  private func stageAndCommit(
    message: String, content: GitCommitContent, amend: Bool, handle: GitRunner.Handle,
    completion: @escaping (GitCommitOutcome) -> Void
  ) {
    let unwritten = { (failure: GitWriteFailure?) in
      completion(GitCommitOutcome(failure, stagedFirst: false))
    }
    select(content.stagingFirst, handle: handle) { selected in
      switch selected {
      case .failure(let failure): unwritten(failure)
      case .success(let selection):
        guard !selection.unmerged else { return unwritten(.conflictsRemain) }
        self.unlessContentDiffers(content, staging: selection.paths, handle: handle, unwritten) {
          self.runOnPaths(["add", "-A"], paths: selection.paths, handle: handle) { staged in
            if let staged { return unwritten(staged) }
            let stagedFirst = !selection.paths.isEmpty
            guard !handle.isCancelled else {
              return completion(.failed(.cancelled, stagedFirst: stagedFirst))
            }
            self.commit(message: message, amend: amend, handle: handle) {
              completion(GitCommitOutcome($0, stagedFirst: stagedFirst))
            }
          }
        }
      }
    }
  }

  private func unlessContentDiffers(
    _ content: GitCommitContent, staging: [String], handle: GitRunner.Handle,
    _ completion: @escaping (GitWriteFailure?) -> Void, then body: @escaping () -> Void
  ) {
    unlessHeadMoved(content.head, handle: handle, completion) {
      self.unlessIndexDiffers(content, staging: staging, handle: handle, completion, then: body)
    }
  }

  private func unlessIndexDiffers(
    _ content: GitCommitContent, staging: [String], handle: GitRunner.Handle,
    _ completion: @escaping (GitWriteFailure?) -> Void, then body: @escaping () -> Void
  ) {
    var staged = [
      "diff", "--cached", "--raw", "--no-abbrev", "-z", "--no-renames", "--ignore-submodules=none",
    ]
    if case .at(let base?, _) = content.head { staged += [base, "--"] }
    runner.run(
      staged, cwd: root, handle: handle,
      transform: { listed -> Result<Bool, GitWriteFailure> in
        if let failure = GitWriteFailure.of(listed) { return .failure(failure) }
        return .success(
          Self.indexVersions(ofRaw: listed.stdout).map(content.matches) == true
            && Set(staging) == Set(content.stagingFirst.flatMap(\.paths)))
      },
      completion: { matched in
        switch matched {
        case .failure(let failure): completion(failure)
        case .success(false): completion(.contentMismatch)
        case .success(true): body()
        }
      })
  }

  private static func indexVersions(ofRaw data: Data) -> [String: GitStatus.IndexVersion]? {
    let tokens = data.split(separator: 0)
    guard tokens.count.isMultiple(of: 2) else { return nil }
    var versions: [String: GitStatus.IndexVersion] = [:]
    for meta in stride(from: 0, to: tokens.count, by: 2) {
      guard let fields = String(bytes: tokens[meta], encoding: .utf8)?.split(separator: " "),
        fields.count == 5, let path = String(bytes: tokens[meta + 1], encoding: .utf8)
      else { return nil }
      versions[path] = GitStatus.IndexVersion(mode: fields[1], object: fields[3])
    }
    return versions
  }

  private func commit(
    message: String, amend: Bool, handle: GitRunner.Handle,
    completion: @escaping (GitWriteFailure?) -> Void
  ) {
    let keepsMessage = amend && message.allSatisfy(\.isWhitespace)
    var args = ["commit"] + (amend ? ["--amend"] : [])
    args +=
      keepsMessage ? ["--no-edit", "--cleanup=verbatim"] : ["--cleanup=whitespace", "-F", "-"]
    runner.run(
      args, cwd: root, stdin: keepsMessage ? nil : Data(message.utf8), handle: handle
    ) { completion(.of($0)) }
  }

  func undoLastCommit(
    head: GitSeenHead, handle: GitRunner.Handle, completion: @escaping (GitWriteFailure?) -> Void
  ) {
    unlessHeadMoved(head, handle: handle, completion) {
      self.unlessHeadIsPushed(handle: handle, completion) {
        self.undoUnpushedLastCommit(handle: handle, completion: completion)
      }
    }
  }

  private func unlessHeadMoved(
    _ head: GitSeenHead, handle: GitRunner.Handle,
    _ completion: @escaping (GitWriteFailure?) -> Void, then body: @escaping () -> Void
  ) {
    guard case .at(let base, let undone) = head else { return body() }
    resolveCommit("HEAD", handle: handle, completion) { current in
      guard let base, undone > 0 else {
        return current == base ? body() : completion(.contentMismatch)
      }
      self.resolveCommit("\(base)~\(undone)", handle: handle, completion) { seen in
        current == seen ? body() : completion(.contentMismatch)
      }
    }
  }

  private func resolveCommit(
    _ name: String, handle: GitRunner.Handle,
    _ completion: @escaping (GitWriteFailure?) -> Void, then body: @escaping (String?) -> Void
  ) {
    let verify = ["rev-parse", "-q", "--verify", name + "^{commit}"]
    runner.run(verify, cwd: root, handle: handle) { parsed in
      if parsed.exited && parsed.status == 1 { return body(nil) }
      if let failure = GitWriteFailure.of(parsed) { return completion(failure) }
      body(parsed.stdoutText.trimmingCharacters(in: .newlines))
    }
  }

  private func unlessHeadIsPushed(
    handle: GitRunner.Handle, _ completion: @escaping (GitWriteFailure?) -> Void,
    then body: @escaping () -> Void
  ) {
    isPushed("HEAD", handle: handle) { pushed in
      switch pushed {
      case .failure(let failure): completion(failure)
      case .success(true): completion(.headPushed)
      case .success(false): body()
      }
    }
  }

  private func undoUnpushedLastCommit(
    handle: GitRunner.Handle, completion: @escaping (GitWriteFailure?) -> Void
  ) {
    let parents = ["rev-list", "--parents", "-n", "1", "HEAD"]
    runner.run(parents, cwd: root, handle: handle) { listed in
      if let failure = GitWriteFailure.of(listed) {
        completion(failure)
        return
      }
      let commits = listed.stdoutText.split(whereSeparator: \.isWhitespace).map(String.init)
      guard let head = commits.first else {
        completion(.reason(GitRepo.failureReason(of: listed)))
        return
      }
      guard commits.count == 1 else {
        self.runner.run(["reset", "--soft", "HEAD~1"], cwd: self.root, handle: handle) {
          completion(.of($0))
        }
        return
      }
      guard !self.isShallowBoundary(head) else { return completion(.shallowBoundary) }
      self.runner.run(["symbolic-ref", "-q", "HEAD"], cwd: self.root, handle: handle) { ref in
        guard ref.isSuccess else {
          completion(ref.exited && ref.status == 1 ? .detached : .of(ref))
          return
        }
        let branch = ref.stdoutText.trimmingCharacters(in: .newlines)
        self.runner.run(["update-ref", "-d", branch, head], cwd: self.root, handle: handle) {
          completion(.of($0))
        }
      }
    }
  }

  func shallowBoundaries() -> Set<String> {
    let shallow = (commonDir as NSString).appendingPathComponent("shallow")
    guard let text = try? String(contentsOfFile: shallow, encoding: .utf8) else { return [] }
    return Set(
      text.split(whereSeparator: \.isNewline).map {
        $0.trimmingCharacters(in: .whitespaces)
      }.filter { !$0.isEmpty })
  }

  func isShallowBoundary(_ commit: String) -> Bool {
    shallowBoundaries().contains(commit)
  }
}
