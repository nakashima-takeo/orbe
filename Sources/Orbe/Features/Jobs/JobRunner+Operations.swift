import Foundation
import OrbeJobCore

/// 人の操作。今の状態ではできないときは、`JobOperationError` を投げる。
extension JobRunner {
  /// ジョブを起動し、実行の ID を返す。無効にしたジョブも起動できる。
  func start(_ job: JobKey, params: [String: JSONValue] = [:]) throws -> UUID {
    try perform { runs, _ in
      guard let stored = try store.job(job) else { throw JobStoreError.notFound }
      let definition = try stored.definition.get()
      let id = UUID()
      let inputs = JobValues(
        params: try definition.resolveParams(params), triggerKind: .manual,
        artifacts: try store.artifacts(of: id).path)
      try submit(
        JobRun(id: id, workspace: job.workspace, definition: definition, inputs: inputs), to: &runs)
      return id
    }
  }

  private func submit(_ run: JobRun, to runs: inout ActiveJobRuns) throws {
    guard workspaceFolder(run.workspace) != nil else {
      throw JobOperationError(reason: "the workspace no longer exists")
    }
    guard runs.submit(run) else {
      throw JobOperationError(reason: "the previous run has not ended")
    }
  }

  func hold(_ step: StepAddress) throws { try update(step.run) { try $0.hold(step.step) } }

  func skip(_ step: StepAddress) throws { try update(step.run) { try $0.skip(step.step) } }

  func release(_ step: StepAddress) throws { try update(step.run) { try $0.release(step.step) } }

  private func update(_ run: UUID, _ change: (inout JobRun) throws -> Void) throws {
    try perform { runs, _ in
      try requireActive(run)
      try runs.update(run, change)
    }
  }

  private func requireActive(_ run: UUID) throws {
    guard runs[run] == nil else { return }
    guard try store.run(run) != nil else { throw JobStoreError.notFound }
    throw JobOperationError(reason: "the run has already ended")
  }

  /// 保存できなくても中断する。保存できないときに拒否すると、ディスクを埋めているジョブを止められない。
  func cancel(_ run: UUID, reason: String? = nil) throws {
    try requireReady()
    try requireActive(run)
    advance { $0.update(run) { try? $0.cancel(reason: reason) } }
  }

  /// まだ始まっていない回をすべて中断し、その件数を返す。
  func cancelWaitingRuns(of job: JobKey) throws -> Int {
    try perform { runs, _ in
      guard try store.job(job) != nil else { throw JobStoreError.notFound }
      let waiting = Set(runs.waitingRuns(in: .job(job)).map(\.id))
      runs.cancel(reason: "cancelled while waiting") { waiting.contains($0.id) }
      return waiting.count
    }
  }

  /// 強制正常。戻り値は、未着手に戻したステップ。
  func forceSucceed(_ step: StepAddress) throws -> [String] {
    try resume(step.run) { try $0.forceSucceed(step.step) }
  }

  /// 途中からのやり直し。戻り値は、未着手に戻したステップ。
  func rerun(_ run: UUID, from steps: Set<String>? = nil) throws -> [String] {
    try resume(run) { try $0.rerun(from: steps) }
  }

  /// 終わった実行にもできる操作。終わっていた実行は、続きがあれば、受け付けからやり直す。
  private func resume(
    _ id: UUID, _ operation: (inout JobRun) throws -> [String]
  ) throws -> [String] {
    let resetSteps = try perform { runs, changes in
      var reset: [String] = []
      guard runs[id] == nil else {
        try runs.update(id) { reset = try operation(&$0) }
        if let run = runs[id] { changes.worktrees = try worktreesToReuse(by: run) }
        return reset
      }
      guard let stored = try store.run(id) else { throw JobStoreError.notFound }
      var run = try stored.run.get()
      reset = try operation(&run)
      changes.worktrees = try worktreesToReuse(by: run)
      if run.isEnded { changes.runs.append(run) } else { try submit(run, to: &runs) }
      return reset
    }
    onRunResumed?(id)
    return resetSteps
  }

  /// 単独で起動した実行を中断し、ジョブを履歴ごと消す。ほかのジョブから呼ばれた実行は、呼んだ実行の一部なので続ける。中断より先に消すと、
  /// 中断を保存する前に強制終了したときに、消したジョブの待っていた実行が、次の起動で動く。中断を保存できなければ、消さない。
  /// 使っているジョブがあれば消さない。ワークスペースの無いジョブは、残っても起動できないので、使われていても消せる。
  func delete(_ job: JobKey) throws -> Bool {
    try requireReady()
    if hasWorkspace(job.workspace) { try requireUnused("job", by: graph().users(of: job)) }
    advance { runs in
      runs.cancel(reason: "the job was deleted") { $0.caller == nil && $0.job == job }
    }
    if isUnsaved { try advanceOrThrow() }
    let isDeleted = try store.deleteJob(job, now: now())
    reloadEventTriggers()
    return isDeleted
  }
}

/// 予定の 1 回への操作。その回だけに効き、定義は変わらない。指せるのは、`schedules(of:)` が返すきっかけの回で、`plannedRuns` の期間より
/// 先でもよい。
extension JobRunner {
  func hold(_ key: PlannedRunKey) throws { try operate(on: key) { try $0.hold(now: $1) } }

  func skip(_ key: PlannedRunKey) throws { try operate(on: key) { try $0.skip(now: $1) } }

  func reschedule(_ key: PlannedRunKey, to date: Date) throws {
    try operate(on: key) { try $0.reschedule(to: date.truncatedToMillis, now: $1) }
  }

  /// 保留かスキップを取り消す。起動日時を過ぎていて、すぐに起動したときは、実行の ID を返す。
  @discardableResult
  func release(_ key: PlannedRunKey) throws -> UUID? {
    try operate(on: key) { _ = try $0.release(now: $1) }
  }

  /// 先行起動。実行の ID を返す。
  func start(_ key: PlannedRunKey) throws -> UUID {
    guard let run = try operate(on: key, { try $0.start(now: $1) }) else {
      preconditionFailure("先行起動した回は、必ず起動済みになる")
    }
    return run
  }

  /// 起動済みになった回は、人の操作で起動した実行として受け付け、実行の ID を返す。受け付けられなければ、予定の回も変えない。
  @discardableResult
  private func operate(
    on key: PlannedRunKey, _ operation: (inout PlannedRun, _ now: Date) throws -> Void
  ) throws -> UUID? {
    try perform { runs, changes in
      let schedules = try store.job(key.trigger.job).map { try self.schedules(of: [$0]) } ?? []
      guard let schedule = schedules.first(where: { $0.address == key.trigger }),
        var planned = schedule.plan.run(scheduledAt: key.scheduledAt)
      else { throw JobStoreError.notFound }
      try operation(&planned, schedule.plan.baseline(at: currentTime()))
      changes.plannedRuns[key] = planned
      switch planned.status {
      case .started:
        let run = try run(for: planned, of: schedule)
        try submit(run, to: &runs)
        return run.id
      // 起動日時が、評価し終えた時刻以前の回は、次の評価の対象に入らない。
      case .skipped where planned.startsAt <= schedule.plan.evaluatedAt:
        runs.dismiss(try run(for: planned, of: schedule), reason: Self.skipReason)
        return nil
      case .planned, .held, .skipped: return nil
      }
    }
  }
}
