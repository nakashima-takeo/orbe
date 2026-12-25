import Foundation
import OrbeJobCore
import XCTest

extension Fixture {
  static let home = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!

  static func run(
    _ job: Fields, in workspace: UUID = home, calledBy caller: StepAddress? = nil
  ) throws -> JobRun {
    JobRun(
      id: UUID(), workspace: workspace, definition: try define(job), caller: caller,
      inputs: JobValues(triggerKind: caller == nil ? .manual : .subjob))
  }
}

struct FakeJobRunner {
  private(set) var active = ActiveJobRuns()
  private var ended: [UUID: JobRun] = [:]
  private var now = Fixture.date("2026-06-19 09:00")
  private let capacities: [String: Int]
  private(set) var started: [StepAddress] = []

  init(capacities: [String: Int] = [:]) { self.capacities = capacities }

  subscript(id: UUID) -> JobRun { active[id] ?? ended[id]! }

  func statuses(_ id: UUID) -> [String: JobRunStatus] { self[id].steps.mapValues(\.status) }

  func cause(_ id: UUID, _ step: String? = nil) -> JobWait.Cause? {
    active.waits(capacities: capacities).first { $0.run == id && $0.step == step }?.cause
  }

  var secondsToDeadline: TimeInterval? { active.nextWaitDeadline?.timeIntervalSince(now) }

  mutating func submit(_ run: JobRun) -> Bool {
    let isAccepted = active.submit(run)
    if isAccepted { ended[run.id] = nil }
    proceed()
    return isAccepted
  }

  mutating func submitAutomatically(_ run: JobRun, waitsForPreviousRun: Bool) {
    active.submitAutomatically(run, waitsForPreviousRun: waitsForPreviousRun)
    proceed()
  }

  mutating func start(
    _ job: Fields, file: StaticString = #filePath, line: UInt = #line
  ) throws -> UUID {
    let run = try Fixture.run(job)
    XCTAssertTrue(submit(run), "起動しない", file: file, line: line)
    return run.id
  }

  mutating func call(_ job: Fields, from caller: StepAddress) throws -> UUID {
    let run = try Fixture.run(job, calledBy: caller)
    try call(run)
    return run.id
  }

  mutating func call(_ run: JobRun) throws {
    try active.call(run)
    ended[run.id] = nil
    proceed()
  }

  mutating func finish(
    _ id: UUID, _ step: String, _ status: StepOutcome = .succeeded, output: String? = nil
  ) {
    let exitCode = status == .succeeded ? 0 : 1
    active.update(id) {
      $0.finish(step, .init(status: status, exitCode: exitCode, output: output))
    }
    proceed()
  }

  mutating func operate(_ id: UUID, _ change: (inout JobRun) throws -> Void) throws {
    if active[id] != nil {
      try active.update(id, change)
      return proceed()
    }
    var run = self[id]
    try change(&run)
    if run.isEnded { ended[id] = run } else { XCTAssertTrue(submit(run), "受け付けられない") }
  }

  mutating func cancelAll(reason: String) {
    active.cancel(reason: reason) { _ in true }
    proceed()
  }

  mutating func wait(_ seconds: TimeInterval) {
    now += seconds
    proceed()
  }

  private mutating func proceed() {
    started = active.startReady(capacities: capacities, now: now)
    for run in active.takeEnded() { ended[run.id] = run }
  }
}

extension XCTestCase {
  func assertRefused<Value: Equatable>(
    _ value: Value, _ message: String = "", file: StaticString = #filePath, line: UInt = #line,
    _ operation: (inout Value) throws -> Void
  ) {
    var changed = value
    XCTAssertThrowsError(try operation(&changed), message, file: file, line: line) {
      XCTAssertFalse(
        ($0 as? JobOperationError)?.reason.isEmpty ?? true, "\($0)", file: file, line: line)
    }
    XCTAssertEqual(changed, value, message, file: file, line: line)
  }
}
