import CryptoKit
import Foundation
import OrbeJobCore

@MainActor
final class RunningCheck {
  enum State {
    case preparing
    case running(BackgroundProcess)
  }

  let id = UUID()
  let trigger: EventTrigger
  let startedAt: Date
  var state = State.preparing
  var isStopRequested = false

  init(_ trigger: EventTrigger, at startedAt: Date) {
    self.trigger = trigger
    self.startedAt = startedAt
  }
}

private struct CheckEnd: Sendable {
  var exitCode: Int?
  var failure: String?
  var errorOutput: String?
  var isPersistent = false
  var outputDigest: String?
  var payload: JSONValue?

  var reason: String? {
    failure.map { failure in errorOutput.map { "\(failure); stderr: \($0)" } ?? failure }
  }
}

extension JobRunner {
  private static let failuresToReport = 3

  func syncWatching() {
    for address in eventTriggers.keys where runs.hasRun(of: address.job) {
      eventTriggers[address]?.noteRun()
    }
    stopOutdatedChecks()
    guard phase == .ready, !isUnsaved, !isQuitting else { return }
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
      let next = trigger.state.nextCheck(
        by: trigger.rules, now: time, isAfterRun: trigger.needsCheckAfterRun && !hasRun)
    else { return nil }
    return max(next, trigger.checkRetryAt ?? next)
  }

  private func start(_ trigger: EventTrigger, at time: Date) {
    let address = trigger.address
    let check = RunningCheck(trigger, at: time)
    guard case .watchCommand(let line, _, let timeout, _) = trigger.rules.source,
      let folder = workspaceFolder(address.job.workspace),
      let artifacts = try? store.artifacts(of: check.id),
      let outputFile = try? store.newOutputFile(of: check.id)
    else { return }
    checks[address] = check
    eventTriggers[address]?.needsCheckAfterRun = runs.hasRun(of: address.job)
    eventTriggers[address]?.checkRetryAt = nil
    launchQueue.async {
      let prepared = Result { () throws -> (JobCommand, BackgroundProcess.Spec) in
        do {
          try FileManager.default.createDirectory(at: artifacts, withIntermediateDirectories: true)
        } catch {
          throw JobCommand.Unlaunchable(reason: "could not create a folder for the command")
        }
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
      return end(check, CheckEnd(failure: Self.reason(error), isPersistent: true))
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
      unsavedChecks.append(.ended(check.id))
      retry(check, after: error)
      armTimer()
    }
  }

  private func retry(_ check: RunningCheck, after error: Error) {
    guard phase == .ready else { return }
    let address = check.trigger.address
    NSLog("%@", "[jobs] failed to save a watch command, retrying: \(error)")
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
      at: time, succeeded: end.failure == nil, exitCode: end.exitCode, reason: end.reason,
      outputDigest: end.outputDigest, isFollowedByRun: trigger.needsCheckAfterRun)
    let isMet = state.record(result, on: condition)
    changes.triggers[trigger.address] = state
    if let failure = end.failure {
      let isLasting =
        condition == .outputChanged
        && state.lastCheck.map { $0.failures >= Self.failuresToReport } == true
      if end.isPersistent || isLasting {
        report(.check, failure, of: trigger.address)
      }
    } else {
      clearReport(.check, of: trigger.address)
    }
    if isMet, let payload = end.payload {
      let hasRun = runs.hasRun(of: trigger.address.job)
      let previous = trigger.state.lastCheck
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
      return CheckEnd(
        exitCode: end.exitCode, failure: end.reason ?? "failed",
        errorOutput: end.errorOutput.flatMap { Self.tail(of: $0.text) },
        isPersistent: outcome.ending == .limited(.elapsed))
    }
    guard !output.isTruncated else {
      return CheckEnd(
        exitCode: exitCode, failure: "the output is larger than \(StepOutput.limit) bytes",
        isPersistent: true)
    }
    guard
      let payload = WatchCheck.payload(output: output.text, json: end.json, exitCode: exitCode)
    else {
      return CheckEnd(
        exitCode: exitCode, failure: "the JSON result is nested too deep", isPersistent: true)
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
