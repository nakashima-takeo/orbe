import CryptoKit
import Foundation
import OrbeJobCore
import os

@MainActor
final class RunningCheck {
  enum State {
    case preparing
    case running(BackgroundProcess)
  }

  let id = UUID()
  let trigger: EventTrigger
  let folder: String
  let startedAt: Date
  var state = State.preparing
  var isStopRequested = false

  init(_ trigger: EventTrigger, in folder: String, at startedAt: Date) {
    self.trigger = trigger
    self.folder = folder
    self.startedAt = startedAt
  }
}

private struct CheckEnd: Sendable {
  var exitCode: Int?
  var failure: String?
  var outputDigest: String?
  var payload: JSONValue?
}

extension JobRunner {
  func syncWatching() {
    for address in eventTriggers.keys where runs.hasRun(of: address.job) {
      eventTriggers[address]?.noteRun()
    }
    stopOutdatedChecks()
    guard phase == .ready, !isUnsaved, startsWork else { return }
    let time = currentTime()
    for trigger in eventTriggers.values {
      if let next = nextCheck(of: trigger, after: time), next <= time { start(trigger, at: time) }
    }
  }

  func noteRuns(_ runs: ActiveJobRuns, in changes: inout JobStateChanges) {
    for (address, trigger) in eventTriggers where runs.hasRun(of: address.job) {
      var state = changes.triggers[address] ?? trigger.state
      state.noteRun()
      if state != trigger.state { changes.triggers[address] = state }
    }
  }

  func nextCheck(of trigger: EventTrigger, after time: Date) -> Date? {
    let job = trigger.address.job
    let hasRun = runs.hasRun(of: job)
    guard checks[trigger.address] == nil,
      !runs.hasWaitingRun(of: job, trigger: trigger.address.trigger),
      !(trigger.rules.skipsDuringRun && hasRun),
      hasRun || !hasWorktreeToReclaim(of: job),
      let folder = workspaceFolder(job.workspace),
      let next = trigger.state.nextCheck(
        by: trigger.rules, in: folder, now: time,
        isAfterRun: trigger.needsCheckAfterRun && !hasRun)
    else { return nil }
    return max(next, trigger.checkRetryAt ?? next)
  }

  private func start(_ trigger: EventTrigger, at time: Date) {
    let address = trigger.address
    guard case .watchCommand(let line, _, let timeout, _) = trigger.rules.source,
      let folder = workspaceFolder(address.job.workspace)
    else { return }
    let check = RunningCheck(trigger, in: folder, at: time)
    guard let artifacts = try? store.artifacts(of: check.id),
      let outputFile = try? store.newOutputFile(of: check.id)
    else { return }
    checks[address] = check
    eventTriggers[address]?.needsCheckAfterRun = runs.hasRun(of: address.job)
    eventTriggers[address]?.checkRetryAt = nil
    launchQueue.async {
      let prepared = Result { () throws -> (JobCommand, BackgroundProcess.Spec) in
        try JobCommand.createArtifacts(artifacts)
        let command = try JobCommand(
          line, timeLimitSeconds: timeout, idleTimeoutSeconds: nil,
          values: JobValues(triggerKind: .watchCommand),
          folder: folder, artifacts: artifacts.path, workspace: address.job.workspace)
        return (command, try command.spec(outputFile: outputFile))
      }
      Self.onMain { self.launch(check, prepared, outputFile: outputFile) }
    }
  }

  private func launch(
    _ check: RunningCheck, _ prepared: Result<(JobCommand, BackgroundProcess.Spec), Error>,
    outputFile: URL
  ) {
    guard !check.isStopRequested else { return end(check, CheckEnd()) }
    let command: JobCommand
    let process: BackgroundProcess
    let record: (pid_t) -> ProcessGroupRecord
    do {
      let (prepared, spec) = try prepared.get()
      record = try store.groupRecords(of: check.id)
      command = prepared
      process = BackgroundProcess(spec, clock: clock)
    } catch {
      return end(check, CheckEnd(failure: Self.reason(error)))
    }
    check.state = .running(process)
    process.startSuspended(
      record: record,
      onLaunch: { group in Self.onMain { self.resume(check, process, group) } },
      { outcome in
        let result = command.checkEnd(outcome, outputFile: outputFile)
        Self.onMain { self.end(check, result) }
      })
  }

  private func resume(_ check: RunningCheck, _ process: BackgroundProcess, _ group: pid_t) {
    guard phase == .ready, !check.isStopRequested else { return process.stop() }
    let launched = JobStateChanges(checks: [.launched(check.id, group: group)])
    do { try record(launched, then: process.resume) } catch {
      retry(check, after: error)
      stop(check)
    }
  }

  private func end(_ check: RunningCheck, _ end: CheckEnd) {
    let address = check.trigger.address
    checks[address] = nil
    defer { notifyIfIdle() }
    guard phase == .ready else { return }
    var next = runs
    var changes = JobStateChanges(checks: [.ended(check.id)])
    do {
      var isBasis = false
      if check.isStopRequested {
        eventTriggers[address]?.repeatCheck(startedAs: check.trigger)
      } else if let trigger = eventTriggers[address] {
        isBasis = try receive(end, of: check, trigger, in: &next, &changes)
      }
      let started = try startAndSave(next, adding: changes)
      if isBasis { eventTriggers[address]?.renewBasis() }
      follow(started)
    } catch {
      unsaved.checks.append(.ended(check.id))
      retry(check, after: error)
      armTimer()
    }
  }

  private func retry(_ check: RunningCheck, after error: Error) {
    guard phase == .ready else { return }
    let address = check.trigger.address
    Log.jobs.warning(
      """
      failed to save a watch command, retrying: \(Log.errorSummary(error), privacy: .public) \
      (\(String(describing: error), privacy: .private))
      """)
    eventTriggers[address]?.checkRetryAt = currentTime() + Self.saveRetryInterval
    eventTriggers[address]?.repeatCheck(startedAs: check.trigger)
  }

  private func receive(
    _ end: CheckEnd, of check: RunningCheck, _ trigger: EventTrigger,
    in runs: inout ActiveJobRuns, _ changes: inout JobStateChanges
  ) throws -> Bool {
    guard case .watchCommand(_, _, _, let condition) = trigger.rules.source else { return false }
    let time = currentTime()
    var state = trigger.state
    let result = WatchCheck(
      at: time, folder: check.folder, succeeded: end.failure == nil, exitCode: end.exitCode,
      reason: end.failure, outputDigest: end.outputDigest,
      isFollowedByRun: trigger.needsCheckAfterRun)
    let isMet = state.record(result, on: condition)
    changes.triggers[trigger.address] = state
    if isMet, let payload = end.payload {
      let hasRun = runs.hasRun(of: trigger.address.job)
      let previous = trigger.state.lastCheck(in: check.folder)
      let event = TriggerEvent(
        at: min(check.startedAt, time), payload: payload,
        isDuringRun: previous != nil && trigger.hadRun || hasRun,
        mayBeOwnChange: previous?.isFollowedByRun == true || hasRun)
      _ = try accept(event, at: trigger.address, asOf: time, in: &runs, &changes)
    }
    return condition.isBasis(result)
  }

  private func stopOutdatedChecks() {
    for (address, check) in checks {
      let trigger = eventTriggers[address]
      let isCurrent =
        !isQuitting && trigger?.rules.trigger == check.trigger.rules.trigger
        && trigger?.state.stop == nil
        && workspaceFolder(address.job.workspace) == check.folder
      if !isCurrent { stop(check) }
    }
  }

  func stop(_ check: RunningCheck) {
    guard !check.isStopRequested else { return }
    check.isStopRequested = true
    if case .running(let process) = check.state { process.stop() }
  }
}

extension JobCommand {
  fileprivate func checkEnd(
    _ outcome: BackgroundProcess.Outcome, outputFile: URL
  ) -> CheckEnd {
    let end = self.end(outcome, outputFile: outputFile)
    guard end.succeeded, let output = end.output, let exitCode = end.exitCode else {
      let errorOutput = end.errorOutput.flatMap { Self.tail(of: $0.text) }
      let reason = [end.reason ?? "failed", errorOutput.map { "stderr: \($0)" }]
      return CheckEnd(
        exitCode: end.exitCode, failure: reason.compactMap(\.self).joined(separator: "; "))
    }
    guard !output.isTruncated else {
      return CheckEnd(
        exitCode: exitCode, failure: "the output is larger than \(StepOutput.limit) bytes")
    }
    guard let payload = WatchCheck.payload(output: output.text, json: end.json) else {
      return CheckEnd(exitCode: exitCode, failure: "the JSON result is nested too deep")
    }
    let digest = SHA256.hash(data: outcome.stdout.data).map { String(format: "%02x", $0) }
    return CheckEnd(exitCode: exitCode, outputDigest: digest.joined(), payload: payload)
  }

  private static func tail(of text: String) -> String? {
    let words = text.components(separatedBy: .whitespacesAndNewlines.union(.controlCharacters))
    let shown = words.filter { !$0.isEmpty }.joined(separator: " ").suffix(1000)
    return shown.isEmpty ? nil : String(shown)
  }
}
