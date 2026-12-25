import Foundation
import OrbeJobCore
import OrbeSessionLog

/// 実行の参照。保存できていない変化があるときは、最後に保存した内容を返す。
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

  /// 実行かステップの会話。利用者が見たいはずの順に並ぶ。
  /// 長く待っている確認待ち、失敗したステップ、最後に終わったもの、動作中のものの順。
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

  /// 終わっていない実行のステップが、動かしている会話か使い終えた会話か。操作できるようになるまでは分からないので、
  /// ジョブの会話をすべて使っているとみなす。
  func isUsing(_ conversation: UUID) -> Bool {
    switch phase {
    case .preparing: harness.isJobConversation(conversation)
    case .ready:
      conversations.contains { $0.id == conversation }
        || runs.runs.contains { run in
          run.steps.values.contains { $0.state.result?.conversation == conversation }
        }
    case .unavailable: false
    }
  }

  /// 始められずに待っている理由。実行の ID で引く。
  func waits() throws -> [UUID: [JobWait]] {
    let capacities = Dictionary(
      uniqueKeysWithValues: try store.resources().map { ($0.name, $0.capacity) })
    return Dictionary(grouping: runs.waits(capacities: capacities), by: \.run)
  }

  /// 動いているステップのエージェントが、利用枠の回復を待っていることの説明。ステップの ID で引く。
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

  /// 動いているステップの記録には、今までに受け取った出力を入れる。受け取りは裏で行い、終わったら `body` を呼ぶ。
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

/// 実行が落ち着く（終わるか、確認待ちになる）のを待つもの。
struct RunWaiter {
  let run: UUID
  let cancelTimeout: () -> Void
  let wake: @MainActor (_ timedOut: Bool) -> Void
}

extension JobRunner {
  /// 実行が終わるか、確認待ちになるか、`seconds` 秒が過ぎたら、`wake` を 1 回だけ呼ぶ。すでに終わっているか、確認待ちなら、その場で呼ぶ。
  /// ジョブ基盤が使えなくなったときと、待つ間に実行が履歴から消えたときも呼ぶので、`wake` の中で実行を読み直す。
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

  /// この実行の変化を保存する前に知らせると、続く参照が、終わる前の内容を返す。
  private func isSettled(_ run: UUID) -> Bool {
    guard phase == .ready else { return true }
    let current = runs[run]
    guard savedRuns[run] == current, unsaved.unreadableRuns[run] == nil else { return false }
    return current.map { $0.status == .waitingInput } ?? true
  }

  /// 待っていた実行が落ち着いた `RunWaiter` を起こす。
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

extension ActiveJobRuns {
  /// まだ始まっていない回。ほかのジョブから呼ばれた実行は含まない。
  func waitingRuns(in scope: JobScope) -> [JobRun] {
    runs.filter { $0.caller == nil && scope.contains($0.job) && $0.status == .queued }
  }
}
