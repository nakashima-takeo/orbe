import Foundation

extension RootFiles {
  @MainActor
  final class Write {
    fileprivate let handle: GitRunner.Handle
    fileprivate var dequeue: (() -> Void)?
    private var hasStarted = false
    private var onStart: (() -> Void)?

    fileprivate init(attended: Bool = true) {
      handle = GitRunner.Handle(attended: attended)
    }

    func cancel() {
      handle.cancel()
      guard let dequeue else { return }
      self.dequeue = nil
      dequeue()
    }

    func whenStarted(_ body: @escaping () -> Void) {
      if hasStarted { body() } else { onStart = body }
    }

    fileprivate func markStarted() {
      hasStarted = true
      let body = onStart
      onStart = nil
      body?()
    }
  }

  typealias WriteBody<Outcome> = (GitRepo, GitRunner.Handle, @escaping (Outcome) -> Void) -> Void

  struct QueuedWrite {
    let write: Write
    let run: (GitRepo, GitRunner.Handle, _ finished: @escaping () -> Void) -> Void
  }

  @discardableResult
  func stage(_ rows: [GitStatus.Row], completion: @escaping (GitWriteFailure?) -> Void) -> Write {
    enqueue({ $0.stage(rows: rows, handle: $1, completion: $2) }, completion)
  }

  @discardableResult
  func unstage(_ rows: [GitStatus.Row], completion: @escaping (GitWriteFailure?) -> Void) -> Write {
    enqueue({ $0.unstage(rows: rows, handle: $1, completion: $2) }, completion)
  }

  @discardableResult
  func discard(
    _ content: GitDiscardContent, completion: @escaping (GitWriteFailure?) -> Void
  ) -> Write {
    enqueue({ $0.discard(content, handle: $1, completion: $2) }, completion)
  }

  @discardableResult
  func stagePartial(
    _ request: GitPartialStage,
    onWriteFinish: ((GitWriteFailure?) -> Void)? = nil,
    completion: @escaping (GitWriteFailure?) -> Void
  ) -> Write {
    enqueue(
      { repo, handle, done in
        repo.stagePartial(request, handle: handle) { failure in
          onWriteFinish?(failure)
          done(failure)
        }
      }, completion)
  }

  @discardableResult
  func unstagePartial(
    _ request: GitPartialUnstage,
    onWriteFinish: ((GitWriteFailure?) -> Void)? = nil,
    completion: @escaping (GitWriteFailure?) -> Void
  ) -> Write {
    enqueue(
      { repo, handle, done in
        repo.unstagePartial(request, handle: handle) { failure in
          onWriteFinish?(failure)
          done(failure)
        }
      }, completion)
  }

  @discardableResult
  func discardPartial(
    _ request: GitPartialDiscard, completion: @escaping (GitWriteFailure?) -> Void
  ) -> Write {
    let fullPath = GitWorktreeRoot.normalizedPath(
      evenIfMissing: (root as NSString).appendingPathComponent(request.path))
    return enqueue(
      { [weak self] repo, handle, done in
        repo.discardPartial(request, handle: handle) { failure in
          if failure == nil, let self {
            let changed = ChangedPaths([fullPath], spelling: self.spelling)
            self.notify { $0.rootFiles(self, filesDidChange: .paths(changed)) }
          }
          done(failure)
        }
      }, completion)
  }

  @discardableResult
  func commit(
    message: String, content: GitCommitContent, amend: Bool = false,
    beforeWrite: (() -> GitWriteFailure?)? = nil,
    completion: @escaping (GitCommitOutcome) -> Void
  ) -> Write {
    enqueue(
      { repo, handle, done in
        if let failure = beforeWrite?() {
          return DispatchQueue.main.async {
            done(.failed(handle.isCancelled ? .cancelled : failure, stagedFirst: false))
          }
        }
        repo.commit(
          message: message, content: content, amend: amend, handle: handle, completion: done)
      },
      completion, refused: { .failed($0, stagedFirst: false) })
  }

  @discardableResult
  func undoLastCommit(
    head: GitSeenHead, completion: @escaping (GitWriteFailure?) -> Void
  ) -> Write {
    enqueue({ $0.undoLastCommit(head: head, handle: $1, completion: $2) }, completion)
  }

  @discardableResult
  func pull(
    onProgress: @escaping (String) -> Void, completion: @escaping (GitWriteFailure?) -> Void
  ) -> Write {
    enqueue(
      { repo, handle, done in
        self.withFreshBranch(handle, done) {
          repo.pull(branch: $0, onProgress: onProgress, handle: handle, completion: done)
        }
      }, completion)
  }

  @discardableResult
  func push(
    onProgress: @escaping (String) -> Void, completion: @escaping (GitWriteFailure?) -> Void
  ) -> Write {
    start(
      Write(),
      { repo, handle, done in
        self.withFreshBranch(handle, done) {
          repo.push(branch: $0, onProgress: onProgress, handle: handle, completion: done)
        }
      }, completion)
  }

  @discardableResult
  func fetch(
    attended: Bool = true, onProgress: @escaping (String) -> Void,
    completion: @escaping (GitWriteFailure?) -> Void
  ) -> Write {
    start(
      Write(attended: attended),
      { $0.fetch(onProgress: onProgress, handle: $1, completion: $2) }, completion)
  }

  private func enqueue(
    _ body: @escaping WriteBody<GitWriteFailure?>,
    _ completion: @escaping (GitWriteFailure?) -> Void
  ) -> Write {
    enqueue(body, completion, refused: { $0 })
  }

  private func enqueue<Outcome>(
    _ body: @escaping WriteBody<Outcome>, _ completion: @escaping (Outcome) -> Void,
    refused: @escaping (GitWriteFailure) -> Outcome
  ) -> Write {
    let write = Write()
    guard repo != nil else { return reject(write) { completion(refused($0)) } }
    write.dequeue = { [self] in
      queuedWrites.removeAll { $0.write === write }
      DispatchQueue.main.async { completion(refused(.cancelled)) }
    }
    queuedWrites.append(
      QueuedWrite(write: write) { [self] repo, handle, finished in
        body(repo, handle) { outcome in
          finished()
          self.complete(refreshesVersions: true) { completion(outcome) }
        }
      })
    startNextWrite()
    return write
  }

  private func startNextWrite() {
    guard !isWriting, let repo, !queuedWrites.isEmpty else { return }
    let next = queuedWrites.removeFirst()
    next.write.dequeue = nil
    isWriting = true
    next.write.markStarted()
    next.run(repo, next.write.handle) { [self] in
      isWriting = false
      startNextWrite()
    }
  }

  private func start(
    _ write: Write, _ body: @escaping WriteBody<GitWriteFailure?>,
    _ completion: @escaping (GitWriteFailure?) -> Void
  ) -> Write {
    guard let repo else { return reject(write, completion) }
    write.markStarted()
    body(repo, write.handle) { [self] failure in
      complete(refreshesVersions: false) { completion(failure) }
    }
    return write
  }

  private func reject(_ write: Write, _ refuse: @escaping (GitWriteFailure) -> Void) -> Write {
    DispatchQueue.main.async { refuse(.notManaged) }
    return write
  }

  private func complete(refreshesVersions: Bool, _ completion: @escaping () -> Void) {
    requestStatusRefresh { [self] in
      if refreshesVersions { requestVersionRefresh() }
      withExtendedLifetime(self) { completion() }
    }
  }

  private func withFreshBranch(
    _ handle: GitRunner.Handle, _ done: @escaping (GitWriteFailure?) -> Void,
    _ body: @escaping (GitStatus.Branch?) -> Void
  ) {
    requestStatusRefresh { [self] in
      guard !handle.isCancelled else { return done(.cancelled) }
      body(status?.branch)
    }
  }
}
