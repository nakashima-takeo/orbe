import Foundation
import OrbeJobCore

extension JobRunner {
  func recover() {
    guard !isQuitting else { return }
    guard store.isAvailable else { return giveUp(store.unavailableReason ?? "") }
    do {
      let attempts = try store.openAttempts()
      let checks = try store.openChecks()
      var groups: [StepAddress: LeftoverProcessGroup] = [:]
      for attempt in attempts {
        guard let number = attempt.processGroup else { continue }
        groups[attempt.step] = try leftoverGroup(number, of: attempt.step.run)
      }
      let checkGroups = try checks.map { try leftoverGroup($0.processGroup, of: $0.id) }
      DispatchQueue.global(qos: .userInitiated).async { [clock, groups] in
        let remaining = LeftoverProcessGroup.stop(
          groups.values + checkGroups, killGrace: JobCommand.grace.kill, clock: clock)
        DispatchQueue.main.async {
          MainActor.assumeIsolated {
            self.restoreRuns(attempts, groups.filter { remaining.contains($0.value) }, checks)
          }
        }
      }
    } catch { giveUp("the job database is unavailable: \(error)") }
  }

  private func leftoverGroup(_ number: pid_t, of run: UUID) throws -> LeftoverProcessGroup {
    LeftoverProcessGroup(
      number: number, record: try store.groupRecords(of: run)(number),
      marker: JobCommand.marker(artifacts: try store.artifacts(of: run).path))
  }

  private func giveUp(_ reason: String) {
    if phase == .preparing { settle(.unavailable(reason)) }
    notifyReady()
  }

  private func restoreRuns(
    _ attempts: [OpenStepAttempt], _ remaining: [StepAddress: LeftoverProcessGroup],
    _ checks: [OpenWatchCheck]
  ) {
    guard !isQuitting else { return }
    guard store.isAvailable else { return giveUp(store.unavailableReason ?? "") }
    var reasons: [StepAddress: String] = [:]
    var notes: [UUID: String] = [:]
    for attempt in attempts {
      guard attempt.processGroup != nil else {
        reasons[attempt.step] = "Orbe ended before this attempt started"
        continue
      }
      guard let group = remaining[attempt.step] else { continue }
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
    areEventTriggersOutdated = true
    do { try loadEventTriggers() } catch {
      NSLog("%@", "[jobs] failed to read triggers, retrying: \(error)")
    }
    let ids = Set(restored.map(\.id))
    let ends = attempts.map(\.step).filter { ids.contains($0.run) }.map {
      StepAttemptEvent.ended($0, StepAttemptEnd(succeeded: false, reason: reason($0)))
    }
    advance(recording: ends, checks: checks.map { .ended($0.id) }) {
      endInterruptedRuns(&$0, reason)
    }
    notifyReady()
  }

  private static let interruption = "Orbe ended before the step finished"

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
  func runsToConfirm(in workspace: UUID?) -> Int {
    runs.runs.count { run in
      run.caller == nil && run.hasActiveSteps && (workspace == nil || run.workspace == workspace)
    }
  }

  func jobCount(in workspace: UUID) -> Int { (try? store.jobCount(in: workspace)) ?? 0 }

  func removeWorkspace(_ workspace: UUID) {
    advance { runs in
      runs.cancel(reason: "the workspace was removed") { $0.workspace == workspace }
    }
    do { try store.deleteJobs(in: workspace, now: now()) } catch {
      NSLog("%@", "[jobs] failed to delete jobs of workspace \(workspace): \(error)")
    }
    reloadEventTriggers()
  }

  func beginShutdown() -> Task<Void, Never>? {
    isQuitting = true
    advance { $0.cancel(reason: "Orbe quit", where: \.hasActiveSteps) }
    guard !commands.isEmpty || !checks.isEmpty else { return nil }
    return Task {
      guard !commands.isEmpty || !checks.isEmpty else { return }
      await withCheckedContinuation { idleWaiters.append($0.resume) }
    }
  }

  func close() {
    isQuitting = true
    for observer in [timeZoneObserver, clockObserver].compactMap(\.self) {
      NotificationCenter.default.removeObserver(observer)
    }
    timeZoneObserver = nil
    clockObserver = nil
    discardRuns("the job database is closed")
    store.close()
  }
}
