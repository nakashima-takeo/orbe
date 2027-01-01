import Foundation
import OrbeJobCore
import os

extension JobRunner {
  func recover() {
    guard !isQuitting else { return }
    guard store.isAvailable else { return giveUp(store.unavailableReason ?? "") }
    do {
      let attempts = try store.openAttempts()
      let checks = try store.openChecks()
      var groups: [StepAddress: [LeftoverProcessGroup]] = [:]
      for attempt in attempts {
        groups[attempt.step] = try leftoverGroups(attempt.processGroups, of: attempt.step.run)
      }
      let checkGroups = try checks.flatMap { try leftoverGroups([$0.processGroup], of: $0.id) }
      DispatchQueue.global(qos: .userInitiated).async { [clock, groups] in
        let remaining = LeftoverProcessGroup.stop(
          groups.values.flatMap(\.self) + checkGroups, killGrace: JobCommand.grace.kill,
          clock: clock)
        DispatchQueue.main.async {
          MainActor.assumeIsolated {
            self.restoreRuns(
              attempts, groups.mapValues { $0.filter(remaining.contains) }, checks)
          }
        }
      }
    } catch { giveUp("the job database is unavailable: \(error)") }
  }

  private func leftoverGroups(
    _ numbers: [pid_t], of run: UUID
  ) throws -> [LeftoverProcessGroup] {
    let record = try store.groupRecords(of: run)
    let marker = JobCommand.marker(artifacts: try store.artifacts(of: run).path)
    return numbers.map { LeftoverProcessGroup(number: $0, record: record($0), marker: marker) }
  }

  func whenReady(_ body: @escaping () -> Void) {
    if phase == .preparing { readyWaiters.append(body) } else { body() }
  }

  private func notifyReady() {
    let waiters = readyWaiters
    readyWaiters = []
    for body in waiters { body() }
  }

  private func giveUp(_ reason: String) {
    if phase == .preparing { settle(.unavailable(reason)) }
    notifyReady()
  }

  private func restoreRuns(
    _ attempts: [OpenStepAttempt], _ remaining: [StepAddress: [LeftoverProcessGroup]],
    _ checks: [OpenWatchCheck]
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
    let unfinished: UnfinishedRuns
    do {
      unfinished = try store.unfinishedRuns()
      leftoverProcesses = try notes.compactMap { run, note in
        try store.directory(of: run).map { LeftoverProcesses(directory: $0, note: note) }
      }
      settle(
        .ready, restored: unfinished.readable, worktrees: try store.unsettledWorktrees())
    } catch { return giveUp("the job database is unavailable: \(error)") }
    for (run, reason) in unfinished.unreadable {
      unsaved.unreadableRuns[run] = notes[run].map { "\(reason); \($0)" } ?? reason
    }
    areEventTriggersOutdated = true
    do { try loadEventTriggers() } catch {
      Log.jobs.warning(
        """
        failed to read triggers, retrying: \(Log.errorSummary(error), privacy: .public) \
        (\(String(describing: error), privacy: .private))
        """)
    }
    let ids = Set(unfinished.readable.map(\.id))
    let ends = attempts.map(\.step).filter { ids.contains($0.run) }.map {
      StepAttemptEvent.ended($0, StepAttemptEnd(succeeded: false, reason: reason($0)))
    }
    let conversations = Dictionary(
      attempts.map { ($0.step, $0.conversation) }, uniquingKeysWith: { $1 })
    advance(recording: ends, checks: checks.map { .ended($0.id) }) { runs in
      endInterruptedRuns(&runs) { step in
        (.init(status: .failed, conversation: conversations[step] ?? nil), reason(step))
      }
    }
    notifyReady()
    deleteUnusedConversations()
  }

  private static let interruption = "Orbe ended before the step finished"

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
      Log.jobs.error(
        """
        failed to delete jobs of workspace \(workspace.uuidString, privacy: .public): \
        \(Log.errorSummary(error), privacy: .public) \
        (\(String(describing: error), privacy: .private))
        """)
    }
    reloadEventTriggers()
  }

  func beginShutdown() -> Task<Void, Never>? {
    isQuitting = true
    advance { $0.cancel(reason: "Orbe quit", where: \.hasActiveSteps) }
    guard !isIdle else { return nil }
    return Task {
      guard !isIdle else { return }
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
