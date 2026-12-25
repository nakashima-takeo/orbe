import Foundation
import OrbeJobCore

/// 動かしているコマンドのステップ。再試行までの間も、同じものを使う。
@MainActor
final class RunningCommand {
  enum State {
    /// 裏で、起動の内容を決めている。
    case preparing
    case running(BackgroundProcess)
    /// 次の再試行までの間。`end` は、前の試行の結果。
    case delaying(end: StepAttemptEnd, cancel: () -> Void)
  }

  let command: JobCommand
  let retryDelay: TimeInterval
  var retriesLeft: Int
  var state = State.preparing
  var isStopRequested = false
  /// 起動したが、動かさずに止めた理由。
  var refusal: String?

  init(_ command: JobCommand, retry: CommandStep.Retry?) {
    self.command = command
    retryDelay = TimeInterval(retry?.delaySeconds ?? 0)
    retriesLeft = retry?.count ?? 0
  }
}

extension JobRunner {
  /// 保存した後に、始まったステップを動かす。
  func begin(_ address: StepAddress) {
    guard let run = runs[address.run], run.steps[address.step]?.status == .running else { return }
    let step = run.definition.step(address.step)
    guard let folder = run.directory else {
      if case .worktree(let base, _) = run.definition.location {
        return awaitWorktree(address, of: run, base: base)
      }
      return fail(address, "the workspace no longer exists")
    }
    switch step.action {
    case .command(let command):
      guard !run.cancelRequested else { return fail(address, "stopped") }
      do {
        let running = RunningCommand(
          try JobCommand(
            command.commandLine, timeLimitSeconds: step.attemptTimeLimitSeconds,
            idleTimeoutSeconds: command.idleTimeoutSeconds, values: run.values, folder: folder,
            artifacts: try store.artifacts(of: run.id).path, workspace: run.workspace),
          retry: command.retry)
        commands[address] = running
        launch(address, running)
      } catch { fail(address, Self.reason(error)) }
    case .subjob(let job, let params):
      do {
        call(try calledRun(address, of: run, job: job, params: params), from: address, step)
      } catch { fail(address, Self.reason(error)) }
    case .harness(let harness):
      guard !run.cancelRequested else { return fail(address, "stopped") }
      do { try converse(address, harness, of: run, folder: folder) } catch {
        fail(address, Self.reason(error))
      }
    }
  }

  func fail(_ address: StepAddress, _ reason: String) {
    finish(
      address, StepAttemptEnd(succeeded: false, reason: reason),
      recordsEnd: runs.recordsAttempts(of: address))
  }

  /// `recordsEnd` は、終わりをまだ記録していない、動かした記録があるか。
  func finish(
    _ address: StepAddress, _ end: StepAttemptEnd, conversation: UUID? = nil, recordsEnd: Bool
  ) {
    var result = end.result
    result.conversation = conversation
    advance(recording: recordsEnd ? [.ended(address, end)] : []) { runs in
      runs.update(address.run) { $0.finish(address.step, result, reason: end.reason) }
    }
  }

  static func reason(_ error: Error) -> String {
    switch error {
    case let error as JobCommand.Unlaunchable: error.reason
    case let error as UnreadableContent: error.reason
    case let error as ExpressionValueError: error.reason
    case let error as JobDefinitionError: error.message
    case let error as JobOperationError: error.reason
    case let error as JobConversations.Unavailable: error.reason
    case let error as JobWorktrees.Failure: error.text
    case let error as HarnessAdapterError: error.localizedMessage(.en)
    default: HarnessSession.describeError(error)
    }
  }

  /// 中断した実行のステップを止め、終わった `subjob` のステップの上限を取り消す。
  func stopCancelledSteps() {
    for step in runs.stepsToStop { stop(step) }
    for (step, cancel) in subjobTimeouts
    where runs[step.run]?.steps[step.step]?.state != .running
      && runs[step.run]?.steps[step.step]?.state != .waitingInput
    {
      cancel()
      subjobTimeouts[step] = nil
    }
  }
}

// MARK: - コマンド

extension JobRunner {
  private func launch(_ address: StepAddress, _ running: RunningCommand) {
    let outputFile: URL
    let artifacts: URL
    do {
      outputFile = try store.newOutputFile(of: address.run)
      artifacts = try store.artifacts(of: address.run)
    } catch {
      return end(address, running, StepAttemptEnd(succeeded: false, reason: Self.reason(error)))
    }
    let command = running.command
    launchQueue.async {
      let spec = Result { () throws -> BackgroundProcess.Spec in
        try FileManager.default.createDirectory(at: artifacts, withIntermediateDirectories: true)
        return try command.spec(outputFile: outputFile)
      }
      Self.onMain { self.start(address, running, spec, outputFile: outputFile) }
    }
  }

  nonisolated static func onMain(_ body: @escaping @MainActor () -> Void) {
    DispatchQueue.main.async { MainActor.assumeIsolated(body) }
  }

  /// 一時停止した状態で起動する。
  private func start(
    _ address: StepAddress, _ running: RunningCommand,
    _ spec: Result<BackgroundProcess.Spec, Error>, outputFile: URL
  ) {
    let process: BackgroundProcess
    let record: (pid_t) -> ProcessGroupRecord
    do {
      guard !running.isStopRequested else { throw JobCommand.Unlaunchable(reason: "stopped") }
      record = try store.groupRecords(of: address.run)
      process = BackgroundProcess(try spec.get(), clock: clock)
    } catch {
      return end(address, running, StepAttemptEnd(succeeded: false, reason: Self.reason(error)))
    }
    running.state = .running(process)
    let command = running.command
    process.startSuspended(
      record: record,
      onLaunch: { group in
        Self.onMain { self.resume(address, running, process, group) }
      },
      { outcome in
        let end = command.end(outcome, outputFile: outputFile)
        try? FileManager.default.removeItem(at: outputFile)
        // 終了コード 0 の後の失敗は、結果の JSON の誤り。コマンドの作業は済んでいるので、繰り返さない。
        let canRetry =
          switch outcome.ending {
          case .launchFailed, .exited(0): false
          default: true
          }
        Self.onMain { self.end(address, running, end, canRetry: canRetry) }
      })
  }

  /// 起動したプロセスグループの番号を保存してから動かす。どの時点で強制終了しても、記録の無いコマンドは動いていない。
  private func resume(
    _ address: StepAddress, _ running: RunningCommand, _ process: BackgroundProcess, _ group: pid_t
  ) {
    guard phase == .ready else { return process.stop() }
    do {
      try record(.init(attempts: [.launched(address, group: group)]), then: process.resume)
    } catch {
      running.refusal = "could not record the process: \(error)"
      process.stop()
    }
  }

  /// 1 回の試行が終わった。
  private func end(
    _ address: StepAddress, _ running: RunningCommand, _ end: StepAttemptEnd,
    canRetry: Bool = false
  ) {
    let end = running.refusal.map { StepAttemptEnd(succeeded: false, reason: $0) } ?? end
    if !end.succeeded, canRetry, running.refusal == nil, running.retriesLeft > 0,
      runs[address.run]?.cancelRequested == false
    {
      running.retriesLeft -= 1
      wait(running.retryDelay, toRetry: address, running, after: end)
      advance(recording: [.ended(address, end)])
      return
    }
    commands[address] = nil
    finish(address, end, recordsEnd: true)
    notifyIfIdle()
  }

  private func wait(
    _ delay: TimeInterval, toRetry address: StepAddress, _ running: RunningCommand,
    after end: StepAttemptEnd
  ) {
    let cancel = clock.schedule(clock.now() + delay, .main) { [weak self] in
      self?.retry(address, running, after: end)
    }
    running.state = .delaying(end: end, cancel: cancel)
  }

  private func retry(
    _ address: StepAddress, _ running: RunningCommand, after end: StepAttemptEnd
  ) {
    do {
      try record(.init(attempts: [.began(address)])) {
        running.state = .preparing
        launch(address, running)
      }
    } catch {
      guard phase == .ready else { return }
      wait(Self.saveRetryInterval, toRetry: address, running, after: end)
    }
  }

  func stop(_ address: StepAddress) {
    stopConversation(address)
    stopCreatingWorktree(of: address.run)
    guard let running = commands[address] else { return }
    switch running.state {
    case .preparing: running.isStopRequested = true
    case .running(let process): process.stop()
    case .delaying(let end, let cancel):
      cancel()
      commands[address] = nil
      finish(address, end, recordsEnd: false)
      notifyIfIdle()
    }
  }
}

// MARK: - subjob

extension JobRunner {
  /// ステップが呼ぶ実行。やり直しで、前に呼んだ実行の続きから始めるときは、その実行。
  private func calledRun(
    _ address: StepAddress, of run: JobRun, job: String, params: [String: ParameterTemplate]
  ) throws -> JobRun {
    if let id = run.steps[address.step]?.calledRun {
      guard let stored = try store.run(id) else { throw JobStoreError.notFound }
      return try stored.run.get()
    }
    guard runs.callers(of: run).count < JobGraph.longestNest else {
      throw JobOperationError(reason: "subjobs nest more than \(JobGraph.longestNest) levels")
    }
    guard let stored = try store.job(JobKey(workspace: run.workspace, id: job)) else {
      throw JobOperationError(reason: "unknown job \"\(job)\"")
    }
    let definition = try stored.definition.get()
    var given: [String: JSONValue] = [:]
    for (name, template) in params {
      do { given[name] = try template.value(run.values) } catch {
        throw JobOperationError(reason: "params.\(name): \(error.reason)")
      }
    }
    let id = UUID()
    let inputs = JobValues(
      params: try definition.resolveParams(given), triggerKind: .subjob,
      artifacts: try store.artifacts(of: id).path)
    return JobRun(
      id: id, workspace: run.workspace, definition: definition, caller: address, inputs: inputs)
  }

  private func call(_ run: JobRun, from address: StepAddress, _ step: JobStep) {
    advance { runs in
      do throws(JobOperationError) { try runs.call(run) } catch {
        runs.update(address.run) {
          $0.finish(address.step, .init(status: .failed), reason: error.reason)
        }
      }
    }
    guard let limit = step.timeLimitSeconds, runs[run.id] != nil else { return }
    let deadline = clock.now() + TimeInterval(limit)
    subjobTimeouts[address] = clock.schedule(deadline, .main) { [weak self] in
      self?.subjobTimeouts[address] = nil
      self?.advance { runs in
        guard runs[run.id] != nil else { return }
        runs.update(run.id) { try? $0.cancel(reason: "timed out after \(limit) s") }
      }
    }
  }
}

extension StepAttemptEnd {
  /// 条件式と後続のステップが参照する結果。
  fileprivate var result: JobValues.StepResult {
    .init(
      status: succeeded ? .succeeded : .failed, exitCode: exitCode, output: output?.text,
      json: json)
  }

  /// 全体が JSON の出力なら、その値。
  static func json(in output: StepOutput) -> JSONValue? {
    output.isTruncated ? nil : try? JSONValue(json: Data(output.text.utf8))
  }
}

extension ActiveJobRuns {
  /// 動かした記録（`StepAttemptEvent`）を残すステップか。
  func recordsAttempts(of step: StepAddress) -> Bool {
    switch self[step.run]?.definition.step(step.step).action {
    case .command, .harness: true
    case .subjob, nil: false
    }
  }
}
