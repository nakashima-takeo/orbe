import Foundation
import OrbeJobCore

/// 起動したときの回収と、終了・ワークスペースの削除での停止。
extension JobRunner {
  /// 前の Orbe が動かしていたプロセスを止めてから、その実行を中断にし、残りの実行を続きから進める。先に中断にすると、リソースが空き、
  /// 残ったプロセスと、次の実行が同時に動く。
  func recover() {
    guard !isQuitting else { return }
    guard store.isAvailable else { return giveUp(store.unavailableReason ?? "") }
    do {
      let attempts = try store.openAttempts()
      let groups = try attempts.compactMap { attempt in
        try attempt.processGroup.map { record in
          LeftoverProcessGroup(
            record: record,
            marker: JobCommand.marker(
              artifacts: try store.artifacts(of: attempt.step.run).path))
        }
      }
      DispatchQueue.global(qos: .userInitiated).async { [clock] in
        let remaining = try? LeftoverProcessGroup.stop(
          groups, killGrace: JobCommand.grace.kill, clock: clock
        ) { records in
          try DispatchQueue.main.sync {
            try MainActor.assumeIsolated {
              try self.saveBeforeStopping { try self.saveProcesses(records, of: attempts) }
            }
          }
        }
        guard let remaining else { return }
        DispatchQueue.main.async {
          MainActor.assumeIsolated { self.restoreRuns(attempts, remaining) }
        }
      }
    } catch { giveUp("the job database is unavailable: \(error)") }
  }

  /// `records` のキーは、`attempts` が持つ記録。
  private func saveProcesses(
    _ records: [ProcessGroupRecord: ProcessGroupRecord], of attempts: [OpenStepAttempt]
  ) throws {
    let events = attempts.compactMap { attempt in
      attempt.processGroup.flatMap { records[$0] }.map {
        StepAttemptEvent.processes(attempt.step, $0)
      }
    }
    try store.save(JobStateChanges(attempts: events), now: now())
  }

  /// 止めている途中で Orbe が終わっても、次の起動で証明できるように、今のプロセスを `save` で保存する。エラーを投げるのは、止めるのを
  /// やめるとき。
  func saveBeforeStopping(_ save: () throws -> Void) throws {
    do { try save() } catch {
      // もう終了するので、続きは次の起動に任せる。
      if isQuitting { throw error }
      // 保存できなくても止める。空き容量を使い切っているプロセスが残ると、保存できないままになる。
      NSLog("%@", "[jobs] failed to save the processes to stop: \(error)")
    }
  }

  private func giveUp(_ reason: String) {
    if phase == .preparing { settle(.unavailable(reason)) }
    notifyReady()
  }

  /// `remaining` は、止められなかったかもしれないプロセスグループ。
  private func restoreRuns(
    _ attempts: [OpenStepAttempt], _ remaining: Set<ProcessGroupRecord>
  ) {
    guard !isQuitting else { return }
    guard store.isAvailable else { return giveUp(store.unavailableReason ?? "") }
    var reasons: [StepAddress: String] = [:]
    var notes: [UUID: String] = [:]
    for attempt in attempts {
      guard let group = attempt.processGroup else {
        reasons[attempt.step] = "Orbe ended before this attempt started"
        continue
      }
      guard remaining.contains(group) else { continue }
      let note = "process group \(group.number) may still be running"
      reasons[attempt.step] = "\(Self.interruption); \(note)"
      notes[attempt.step.run] = notes[attempt.step.run].map { "\($0); \(note)" } ?? note
    }
    let reason = { (step: StepAddress) in reasons[step] ?? Self.interruption }
    let restored: [JobRun]
    do {
      try store.endUnreadableRuns(now: now(), notes: notes)
      restored = try store.activeRuns().map { try $0.run.get() }
    } catch { return giveUp("the job database is unavailable: \(error)") }
    settle(.ready, restored: restored)
    let ids = Set(restored.map(\.id))
    let ends = attempts.map(\.step).filter { ids.contains($0.run) }.map {
      StepAttemptEvent.ended($0, StepAttemptEnd(succeeded: false, reason: reason($0)))
    }
    advance(recording: ends) { endInterruptedRuns(&$0, reason) }
    notifyReady()
  }

  private static let interruption = "Orbe ended before the step finished"

  /// `reason` は、動いていたステップを終わらせる理由。実行の理由に付けると、終了の前に中断を求めていた実行では残らない。
  private func endInterruptedRuns(
    _ runs: inout ActiveJobRuns, _ reason: (StepAddress) -> String
  ) {
    runs.cancel(reason: "the workspace no longer exists") { [workspaceFolder] in
      workspaceFolder($0.workspace) == nil
    }
    runs.cancel(reason: Self.interruption, where: \.hasActiveSteps)
    for step in runs.stepsToStop {
      runs.update(step.run) {
        $0.finish(step.step, .init(status: .failed), reason: reason(step))
      }
    }
    runs.markCarriedOver()
  }
}

extension JobRunner {
  /// 終了か、画面からのワークスペースの削除の前に、止めてよいかを確認する実行の数。`workspace` が nil なら全体。ほかのジョブから呼ばれた
  /// 実行は、いちばん外側の実行に含めて数える。
  func runsToConfirm(in workspace: UUID?) -> Int {
    runs.runs.count { run in
      run.caller == nil && run.hasActiveSteps && (workspace == nil || run.workspace == workspace)
    }
  }

  /// 登録したジョブの数。ジョブ DB を使えなければ 0。数がまだ分からないときも 0 になるので、`whenReady` を待ってから呼ぶ。
  func jobCount(in workspace: UUID) -> Int { (try? store.jobCount(in: workspace)) ?? 0 }

  /// ワークスペースの実行をすべて中断し、ジョブを履歴ごと消す。
  func removeWorkspace(_ workspace: UUID) {
    advance { runs in
      runs.cancel(reason: "the workspace was removed") { $0.workspace == workspace }
    }
    do { try store.deleteJobs(in: workspace, now: now()) } catch {
      NSLog("%@", "[jobs] failed to delete jobs of workspace \(workspace): \(error)")
    }
  }

  /// 動いているステップのある実行を中断し、プロセスがすべて止まるのを待つ `Task` を返す。待つものが無ければ nil。待っている実行は、
  /// 次の起動で続ける。
  func beginShutdown() -> Task<Void, Never>? {
    isQuitting = true
    advance { $0.cancel(reason: "Orbe quit", where: \.hasActiveSteps) }
    guard !commands.isEmpty else { return nil }
    return Task {
      guard !commands.isEmpty else { return }
      await withCheckedContinuation { idleWaiters.append($0.resume) }
    }
  }

  /// DB を閉じる。止まりきっていないプロセスは、次の起動の回収が止める。
  func close() {
    isQuitting = true
    timeZoneObserver.map(NotificationCenter.default.removeObserver)
    timeZoneObserver = nil
    abandon("the job database is closed")
    store.close()
  }
}
