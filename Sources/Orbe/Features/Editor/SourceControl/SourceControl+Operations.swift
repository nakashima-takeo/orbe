import Foundation

private enum PartialWriteState {
  case pending
  case succeeded
  case failed
}

extension SourceControl {
  @discardableResult
  func stage(_ rows: [GitStatus.Row]) -> Operation? {
    run(.stage, .stage) { files, done in files.stage(rows, completion: done) }
  }

  @discardableResult
  func unstage(_ rows: [GitStatus.Row]) -> Operation? {
    run(.unstage, .unstage) { files, done in files.unstage(rows, completion: done) }
  }

  @discardableResult
  func discard(_ content: GitDiscardContent) -> Operation? {
    run(.discard, .discard) { files, done in files.discard(content, completion: done) }
  }

  @MainActor
  final class PartialWriteToken {
    private var state: PartialWriteState = .pending

    func markFinished(_ failure: GitWriteFailure?) {
      guard state == .pending else { return }
      state = failure == nil ? .succeeded : .failed
    }

    func markFailed() {
      guard state == .pending else { return }
      state = .failed
    }

    var didSucceed: Bool { state == .succeeded }
  }

  @discardableResult
  func stagePartial(_ request: GitPartialStage) -> Operation? {
    runPartial(.stage, .stage) { files, onWriteFinish, done in
      files.stagePartial(request, onWriteFinish: onWriteFinish, completion: done)
    }
  }

  @discardableResult
  func unstagePartial(_ request: GitPartialUnstage) -> Operation? {
    runPartial(.unstage, .unstage) { files, onWriteFinish, done in
      files.unstagePartial(request, onWriteFinish: onWriteFinish, completion: done)
    }
  }

  @discardableResult
  func discardPartial(_ request: GitPartialDiscard) -> Operation? {
    run(.discard, .discard) { files, done in files.discardPartial(request, completion: done) }
  }

  @discardableResult
  func commit(
    _ content: GitCommitContent, rejectingAsMismatch: Bool = false,
    requiredPartials: [PartialWriteToken] = []
  ) -> Operation? {
    commit(
      content, amend: false, rejectingAsMismatch: rejectingAsMismatch,
      requiredPartials: requiredPartials)
  }

  @discardableResult
  func amend(
    _ content: GitCommitContent, rejectingAsMismatch: Bool = false,
    requiredPartials: [PartialWriteToken] = []
  ) -> Operation? {
    commit(
      content, amend: true, rejectingAsMismatch: rejectingAsMismatch,
      requiredPartials: requiredPartials)
  }

  private func commit(
    _ content: GitCommitContent, amend: Bool, rejectingAsMismatch: Bool,
    requiredPartials: [PartialWriteToken]
  ) -> Operation? {
    let message = self.message
    let step: Step = amend ? .amend : .commit
    let preflight = makeCommitPreflight(
      rejectingAsMismatch: rejectingAsMismatch, requiredPartials: requiredPartials)
    return run(amend ? .amend : .commit, step) { [weak self] files, done, operation in
      self?.attach(
        files.commit(
          message: message, content: content, amend: amend, beforeWrite: preflight
        ) { outcome in
          self?.commitDidFinish(operation, outcome, message: message)
          done(outcome.failure)
        }, step: step, to: operation)
    }
  }

  @discardableResult
  func undoLastCommit(_ head: GitSeenHead) -> Operation? {
    run(.undo, .undo) { files, done in files.undoLastCommit(head: head, completion: done) }
  }

  @discardableResult
  func pull() -> Operation? {
    run(.pull, .network(.pull)) { [weak self] files, done, operation in
      self?.pull(files, operation, done)
    }
  }

  func push() {
    run(.push, .network(.push)) { [weak self] files, done, operation in
      self?.push(files, operation, done)
    }
  }

  func fetch() {
    run(.fetch, .network(.fetch)) { [weak self] files, done, operation in
      self?.network(.fetch, of: operation, done) { finished in
        files.fetch(
          onProgress: { [weak self] in self?.report($0, of: operation) }, completion: finished)
      }
    }
  }

  @discardableResult
  func sync() -> Operation? {
    run(.sync, .network(.pull)) { [weak self] files, done, operation in
      self?.pull(files, operation) { failure in
        self?.continueStep(operation, after: failure, done) { self?.push(files, operation, done) }
      }
    }
  }

  func publish() {
    run(.publish, .network(.push)) { [weak self] files, done, operation in
      self?.push(files, operation, done)
    }
  }

  @discardableResult
  func commitAndPush(
    _ content: GitCommitContent, rejectingAsMismatch: Bool = false,
    requiredPartials: [PartialWriteToken] = []
  ) -> Operation? {
    let message = self.message
    let preflight = makeCommitPreflight(
      rejectingAsMismatch: rejectingAsMismatch, requiredPartials: requiredPartials)
    return run(.commitAndPush, .commit) { [weak self] files, done, operation in
      self?.attach(
        files.commit(message: message, content: content, beforeWrite: preflight) { outcome in
          self?.commitDidFinish(operation, outcome, message: message)
          self?.continueStep(operation, after: outcome.failure, done) {
            self?.push(files, operation, done)
          }
        }, step: .commit, to: operation)
    }
  }

  private func makeCommitPreflight(
    rejectingAsMismatch: Bool, requiredPartials: [PartialWriteToken]
  ) -> (() -> GitWriteFailure?)? {
    guard rejectingAsMismatch || !requiredPartials.isEmpty else { return nil }
    return {
      if rejectingAsMismatch || requiredPartials.contains(where: { !$0.didSucceed }) {
        return .contentMismatch
      }
      return nil
    }
  }

  private func runPartial(
    _ kind: Kind, _ step: Step,
    _ write:
      @escaping (
        RootFiles, @escaping (GitWriteFailure?) -> Void, @escaping (GitWriteFailure?) -> Void
      ) -> RootFiles.Write
  ) -> Operation? {
    run(kind, step) { [weak self] files, done, operation in
      guard let self else { return }
      let token = PartialWriteToken()
      operation.partialToken = token
      attach(
        write(
          files,
          { token.markFinished($0) },
          { failure in
            token.markFinished(failure)
            done(failure)
          }),
        step: step, to: operation)
    }
  }

  private func pull(
    _ files: RootFiles, _ operation: Operation, _ done: @escaping (GitWriteFailure?) -> Void
  ) {
    network(.pull, of: operation, done) { [weak self] finished in
      files.pull(
        onProgress: { self?.report($0, of: operation) }, completion: finished)
    }
  }

  private func push(
    _ files: RootFiles, _ operation: Operation, _ done: @escaping (GitWriteFailure?) -> Void
  ) {
    network(.push, of: operation, done) { [weak self] finished in
      files.push(
        onProgress: { self?.report($0, of: operation) }, completion: finished)
    }
  }

  private func network(
    _ step: NetworkStep, of operation: Operation, _ done: @escaping (GitWriteFailure?) -> Void,
    _ write: @escaping (@escaping (GitWriteFailure?) -> Void) -> RootFiles.Write
  ) {
    let autoFetch = operation.autoFetch
    let start: () -> Void = { [weak self] in
      self?.attach(
        write { failure in
          autoFetch?.networkStepDidFinish(step, failure)
          done(failure)
        }, step: .network(step), to: operation)
    }
    guard let autoFetch,
      let withdraw = autoFetch.yield(then: { [weak self] in
        self?.endYielding(operation)
        start()
      })
    else { return start() }
    beginYielding(operation, before: .network(step)) {
      withdraw()
      done(.cancelled)
    }
  }

  private func commitDidFinish(
    _ operation: Operation, _ outcome: GitCommitOutcome, message committed: String
  ) {
    if outcome == .committed { clearMessage(ifStill: committed) }
    finishFirstStep(operation, FirstStepOutcome(outcome))
  }

  private func continueStep(
    _ operation: Operation, after failure: GitWriteFailure?,
    _ done: @escaping (GitWriteFailure?) -> Void, next: () -> Void
  ) {
    finishFirstStep(operation, FirstStepOutcome(failure))
    guard failure == nil else { return done(failure) }
    guard !operation.isStopped else { return done(.cancelled) }
    next()
  }

  private func clearMessage(ifStill committed: String) {
    if message == committed { message = "" }
  }

  @discardableResult
  private func run(
    _ kind: Kind, _ step: Step,
    _ write: @escaping (RootFiles, @escaping (GitWriteFailure?) -> Void) -> RootFiles.Write
  ) -> Operation? {
    run(kind, step) { [weak self] files, done, operation in
      self?.attach(write(files, done), step: step, to: operation)
    }
  }

  @discardableResult
  private func run(
    _ kind: Kind, _ step: Step,
    _ body: @escaping (RootFiles, @escaping (GitWriteFailure?) -> Void, Operation) -> Void
  ) -> Operation? {
    guard let operation = enqueue(kind, step) else { return nil }
    let done: (GitWriteFailure?) -> Void = { [weak self, operation] failure in
      self?.finish(operation, failure)
    }
    if kind.isNetwork, let repo = operation.files.repo {
      let autoFetch = ScmAutoFetch.shared(for: repo)
      autoFetch.humanWillStart()
      operation.autoFetch = autoFetch
    }
    body(operation.files, done, operation)
    return operation
  }
}
