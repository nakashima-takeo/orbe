import Foundation
import OrbeJobCore

extension JobRunner {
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

  func cancel(_ run: UUID, reason: String? = nil) throws {
    try requireReady()
    try requireActive(run)
    advance { $0.update(run) { try? $0.cancel(reason: reason) } }
  }

  func cancelWaitingRuns(of job: JobKey) throws -> Int {
    try perform { runs, _ in
      guard try store.job(job) != nil else { throw JobStoreError.notFound }
      let waiting = Set(runs.waitingRuns(in: .job(job)).map(\.id))
      runs.cancel(reason: "cancelled while waiting") { waiting.contains($0.id) }
      return waiting.count
    }
  }

  func forceSucceed(_ step: StepAddress) throws -> [String] {
    try resume(step.run) { try $0.forceSucceed(step.step) }
  }

  func rerun(_ run: UUID, from steps: Set<String>? = nil) throws -> [String] {
    try resume(run) { try $0.rerun(from: steps) }
  }

  private func resume(
    _ id: UUID, _ operation: (inout JobRun) throws -> [String]
  ) throws -> [String] {
    try perform { runs, changes in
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
    } then: {
      onRunResumed?(id)
      releaseConversations(usedBy: [])
    }
  }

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

extension JobRunner {
  func hold(_ key: PlannedRunKey) throws { try operate(on: key) { try $0.hold(now: $1) } }

  func skip(_ key: PlannedRunKey) throws { try operate(on: key) { try $0.skip(now: $1) } }

  func reschedule(_ key: PlannedRunKey, to date: Date) throws {
    try operate(on: key) { try $0.reschedule(to: date.truncatedToMillis, now: $1) }
  }

  @discardableResult
  func release(_ key: PlannedRunKey) throws -> UUID? {
    try operate(on: key) { _ = try $0.release(now: $1) }
  }

  func start(_ key: PlannedRunKey) throws -> UUID {
    guard let run = try operate(on: key, { try $0.start(now: $1) }) else {
      preconditionFailure("先行起動した回は、必ず起動済みになる")
    }
    return run
  }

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
      case .skipped where planned.startsAt <= schedule.plan.evaluatedAt:
        runs.dismiss(try run(for: planned, of: schedule), reason: Self.skipReason)
        return nil
      case .planned, .held, .skipped: return nil
      }
    }
  }
}
