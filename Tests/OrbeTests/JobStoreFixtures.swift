import Foundation
import OrbeJobCore
import XCTest

@testable import Orbe

typealias JobFields = [String: Any]

extension JobStore {
  func summary(of run: UUID) throws -> RunSummary { try detail(of: run).summary }

  func attempts(of step: StepAddress) throws -> [LoggedAttempt] {
    let range = RunLogRange(step: step.step, attempt: nil, tailBytes: StepOutput.limit)
    return try log(of: step.run, range).attempts
  }
}

extension LoggedAttempt {
  init(_ step: String, from startedAt: Date, to endedAt: Date, _ end: StepAttemptEnd) {
    self.init(
      step: step, number: 1, startedAt: startedAt, endedAt: endedAt, succeeded: end.succeeded,
      reason: end.reason, exitCode: end.exitCode, conversation: nil,
      output: end.output.map { OutputTail($0, bytes: StepOutput.limit) },
      errorOutput: end.errorOutput.map { OutputTail($0, bytes: StepOutput.limit) },
      json: end.json, jsonBytes: end.json?.compactText.utf8.count)
  }
}

extension JobStoreTests {
  nonisolated static func define(
    _ id: String, _ fields: JobFields = [:], steps: [JobFields] = [command("a")]
  ) throws -> JobDefinition {
    let job = ["id": id, "steps": steps].merging(fields) { $1 }
    return try JobDefinition(json: JSONSerialization.data(withJSONObject: job))
  }

  nonisolated static func command(_ id: String, _ fields: JobFields = [:]) -> JobFields {
    ["id": id, "kind": "command", "shell": "true"].merging(fields) { $1 }
  }

  nonisolated static func schedule(
    _ id: String, at time: String = "22:00", calendar: String? = nil
  ) -> JobFields {
    let rule: JobFields = ["kind": "weekly", "weekdays": ["mon"], "at": [time]]
    let trigger: JobFields = ["id": id, "kind": "schedule", "rule": rule]
    return trigger.merging(calendar.map { ["calendar": $0] } ?? [:]) { $1 }
  }

  nonisolated static func event(_ id: String) -> JobFields {
    ["id": id, "kind": "customEvent", "event": "pushed"]
  }

  nonisolated static func calendar(
    _ id: String, _ fields: JobFields = [:]
  ) throws -> JobCalendarDefinition {
    let calendar = ["id": id, "closedWeekdays": ["sat", "sun"]].merging(fields) { $1 }
    return try JobCalendarDefinition(json: JSONSerialization.data(withJSONObject: calendar))
  }
}

@MainActor
struct StoredJobRunner {
  let store: JobStore
  var now: Date
  private(set) var active = ActiveJobRuns()

  init(_ store: JobStore, now: Date) {
    self.store = store
    self.now = now
  }

  @discardableResult
  mutating func start(
    _ job: JobDefinition, inputs: JobValues = JobValues(triggerKind: .manual),
    calledBy caller: StepAddress? = nil
  ) throws -> UUID {
    let id = UUID()
    var inputs = inputs
    inputs.artifacts = try store.artifacts(of: id).path
    let run = JobRun(
      id: id, workspace: JobStoreTests.workspace, definition: job, caller: caller, inputs: inputs)
    if caller == nil { XCTAssertTrue(active.submit(run)) } else { try active.call(run) }
    try save()
    return id
  }

  mutating func finish(
    _ run: UUID, _ step: String, _ end: StepAttemptEnd, conversation: UUID? = nil
  ) throws {
    active.update(run) {
      $0.finish(
        step,
        .init(
          status: end.succeeded ? .succeeded : .failed, exitCode: end.exitCode,
          output: end.output?.text, json: end.json, conversation: conversation),
        reason: end.reason)
    }
    try save([.ended(StepAddress(run: run, step: step), end)])
  }

  mutating func operate(_ id: UUID, _ change: (inout JobRun) throws -> Void) throws {
    if active[id] != nil {
      try active.update(id, change)
      return try save()
    }
    var run = try XCTUnwrap(store.run(id)).run.get()
    try change(&run)
    if run.isEnded { return try store.save(JobStateChanges(runs: [run]), now: now) }
    XCTAssertTrue(active.submit(run))
    try save()
  }

  private mutating func save(_ ended: [StepAttemptEvent] = []) throws {
    let started = active.startReady(capacities: [:], now: now).filter { address in
      let step = active[address.run]?.definition.steps.first { $0.id == address.step }
      if case .subjob = step?.action { return false }
      return true
    }
    try store.save(
      JobStateChanges(
        runs: active.runs + active.takeEnded(), attempts: ended + started.map { .began($0) }),
      now: now)
  }
}
