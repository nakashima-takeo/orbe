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
      var groups: [StepAddress: [LeftoverProcessGroup]] = [:]
      for attempt in attempts {
        let run = attempt.step.run
        let record = try store.groupRecords(of: run)
        let marker = JobCommand.marker(artifacts: try store.artifacts(of: run).path)
        groups[attempt.step] = attempt.processGroups.map {
          LeftoverProcessGroup(number: $0, record: record($0), marker: marker)
        }
      }
      DispatchQueue.global(qos: .userInitiated).async { [clock, groups] in
        let remaining = LeftoverProcessGroup.stop(
          groups.values.flatMap(\.self), killGrace: JobCommand.grace.kill, clock: clock)
        DispatchQueue.main.async {
          MainActor.assumeIsolated {
            self.restoreRuns(
              attempts, groups.mapValues { $0.filter(remaining.contains) })
          }
        }
      }
    } catch { giveUp("the job database is unavailable: \(error)") }
  }

  private func giveUp(_ reason: String) {
    if phase == .preparing { settle(.unavailable(reason)) }
    notifyReady()
  }

  /// `remaining` は、止められなかったかもしれないプロセスグループ。
  private func restoreRuns(
    _ attempts: [OpenStepAttempt], _ remaining: [StepAddress: [LeftoverProcessGroup]]
  ) {
    guard !isQuitting else { return }
    guard store.isAvailable else { return giveUp(store.unavailableReason ?? "") }
    var reasons: [StepAddress: String] = [:]
    var notes: [UUID: String] = [:]
    for attempt in attempts {
      guard !attempt.processGroups.isEmpty else {
        reasons[attempt.step] = "Orbe ended before this attempt started"
        continue
      }
      guard let left = remaining[attempt.step], !left.isEmpty else { continue }
      let note = left.map { "process group \($0.number) may still be running" }
        .joined(separator: "; ")
      reasons[attempt.step] = "\(Self.interruption); \(note)"
      notes[attempt.step.run] = notes[attempt.step.run].map { "\($0); \(note)" } ?? note
    }
    let reason = { (step: StepAddress) in reasons[step] ?? Self.interruption }
    let restored: [JobRun]
    do {
      try store.endUnreadableRuns(now: now(), notes: notes)
      restored = try store.activeRuns().map { try $0.run.get() }
      leftoverProcesses = try notes.compactMap { run, note in
        try store.directory(of: run).map { LeftoverProcesses(directory: $0, note: note) }
      }
      settle(.ready, restored: restored, worktrees: try store.unsettledWorktrees())
    } catch { return giveUp("the job database is unavailable: \(error)") }
    let ids = Set(restored.map(\.id))
    let ends = attempts.map(\.step).filter { ids.contains($0.run) }.map {
      StepAttemptEvent.ended($0, StepAttemptEnd(succeeded: false, reason: reason($0)))
    }
    let conversations = Dictionary(
      attempts.map { ($0.step, $0.conversation) }, uniquingKeysWith: { $1 })
    advance(recording: ends) { runs in
      endInterruptedRuns(&runs) { step in
        (.init(status: .failed, conversation: conversations[step] ?? nil), reason(step))
      }
    }
    notifyReady()
    deleteUnusedConversations()
  }

  private static let interruption = "Orbe ended before the step finished"

  /// `ending` は、動いていたステップの結果と、終わらせる理由。理由を実行に付けると、終了の前に中断を求めていた実行では残らない。
  private func endInterruptedRuns(
    _ runs: inout ActiveJobRuns, _ ending: (StepAddress) -> (JobValues.StepResult, String)
  ) {
    runs.cancel(reason: "the workspace no longer exists") { [workspaceFolder] in
      workspaceFolder($0.workspace) == nil
    }
    runs.cancel(reason: Self.interruption, where: \.hasActiveSteps)
    for step in runs.stepsToStop {
      let (result, reason) = ending(step)
      runs.update(step.run) { $0.finish(step.step, result, reason: reason) }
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
    guard !isIdle else { return nil }
    return Task {
      guard !isIdle else { return }
      await withCheckedContinuation { idleWaiters.append($0.resume) }
    }
  }

  /// DB を閉じる。止まりきっていないプロセスは、次の起動の回収が止める。ここで止め始めると、止まるのを待てないので、止め始めた後に始まった
  /// プロセスだけが残って、次の起動で証明できないことがある。
  func close() {
    isQuitting = true
    timeZoneObserver.map(NotificationCenter.default.removeObserver)
    timeZoneObserver = nil
    discardRuns("the job database is closed")
    store.close()
  }
}
