import Foundation
import OrbeJobCore
import OrbeSessionLog

extension JobRunner {
  func history(in scope: JobScope, before: Int?, limit: Int) throws -> RunPage {
    try requireReady()
    switch scope {
    case .all: break
    case .workspace(let id): if try store.jobCount(in: id) == 0 { try requireWorkspace(id) }
    case .job(let key): if try store.job(key) == nil { throw JobStoreError.notFound }
    }
    return try store.history(in: scope, before: before, limit: limit)
  }

  func detail(of run: UUID) throws -> RunDetail {
    try requireReady()
    return try store.detail(of: run)
  }

  func conversationsToOpen(of run: UUID, step: String? = nil) throws -> [StepConversation] {
    try requireReady()
    let all = try store.conversations(of: run, step: step)
    let waits = conversations.compactMap { running in
      running.wait.map { (step: running.address, since: $0.since) }
    }.sorted { $0.since < $1.since }
    let waiting = waits.compactMap { wait in all.first { $0.step == wait.step } }
    let others = all.filter { !waiting.contains($0) }
    return waiting + others.filter(\.hasFailed) + others.filter { !$0.hasFailed }
  }

  func isUsing(_ conversation: UUID) -> Bool {
    switch phase {
    case .preparing: harness.isJobConversation(conversation)
    case .ready:
      conversations.contains { $0.id == conversation }
        || runs.runs.contains { $0.conversations.contains(conversation) }
    case .unavailable: false
    }
  }

  func waits() throws -> [UUID: [JobWait]] {
    let capacities = Dictionary(
      uniqueKeysWithValues: try store.resources().map { ($0.name, $0.capacity) })
    return Dictionary(grouping: runs.waits(capacities: capacities), by: \.run)
  }

  func quotaWaits(of run: UUID) -> [String: String] {
    let waiting = conversations.filter { $0.address.run == run }.compactMap { running in
      let waits = running.hub?.sessionList.compactMap(\.recoveryWait) ?? []
      let recovery = waits.compactMap(\.earliestRecoveryAt).min()
      return waits.isEmpty
        ? nil
        : (
          running.address.step,
          "waiting for quota to recover"
            + (recovery.map { " at \(SessionEvent.iso8601($0))" } ?? "")
        )
    }
    return Dictionary(uniqueKeysWithValues: waiting)
  }

  func readLog(
    of run: UUID, _ range: RunLogRange, _ body: @escaping @MainActor (RunLog) -> Void
  ) throws {
    try requireReady()
    let saved = try store.log(of: run, range)
    let running = saved.attempts.indices.compactMap { index -> (Int, BackgroundProcess)? in
      let attempt = saved.attempts[index]
      guard attempt.endedAt == nil,
        case .running(let process)? = commands[StepAddress(run: run, step: attempt.step)]?.state
      else { return nil }
      return (index, process)
    }
    Task {
      var log = saved
      for (index, process) in running {
        let (stdout, stderr) = await withCheckedContinuation { continuation in
          process.readCaptured { continuation.resume(returning: ($0, $1)) }
        }
        log.attempts[index].output = OutputTail(
          StepOutput(stdout, isRunning: true), bytes: range.tailBytes)
        log.attempts[index].errorOutput = OutputTail(
          StepOutput(stderr, isRunning: true), bytes: range.tailBytes)
      }
      body(log)
    }
  }
}

struct RunWaiter {
  let run: UUID
  let cancelTimeout: () -> Void
  let wake: @MainActor (_ timedOut: Bool) -> Void
}

extension JobRunner {
  func wait(
    for run: UUID, seconds: TimeInterval,
    _ wake: @escaping @MainActor (_ timedOut: Bool) -> Void
  ) throws {
    try requireReady()
    guard !isSettled(run) else { return wake(false) }
    let id = UUID()
    let cancel = clock.schedule(clock.now() + seconds, .main) { [weak self] in
      self?.runWaiters.removeValue(forKey: id)?.wake(true)
    }
    runWaiters[id] = RunWaiter(run: run, cancelTimeout: cancel, wake: wake)
  }

  private func isSettled(_ run: UUID) -> Bool {
    guard phase == .ready else { return true }
    let current = runs[run]
    guard savedRuns[run] == current, unsaved.unreadableRuns[run] == nil else { return false }
    return current.map { $0.status == .waitingInput } ?? true
  }

  func wakeRunWaiters() {
    let woken = runWaiters.filter { isSettled($0.value.run) }
    for (id, waiter) in woken {
      runWaiters[id] = nil
      waiter.cancelTimeout()
    }
    for waiter in woken.values { waiter.wake(false) }
  }
}

extension JobScope {
  func contains(_ job: JobKey) -> Bool {
    switch self {
    case .all: true
    case .workspace(let id): job.workspace == id
    case .job(let key): job == key
    }
  }
}

extension JobRun {
  var conversations: [UUID] { steps.values.compactMap { $0.state.result?.conversation } }
}

extension ActiveJobRuns {
  func waitingRuns(in scope: JobScope) -> [JobRun] {
    runs.filter { $0.caller == nil && scope.contains($0.job) && $0.status == .queued }
  }
}
