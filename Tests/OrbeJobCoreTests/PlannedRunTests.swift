import OrbeJobCore
import XCTest

final class PlannedRunTests: XCTestCase {
  private typealias Operation = (inout PlannedRun) throws -> Void

  private static let before = Fixture.date("2026-06-19 08:00")
  private static let time = Fixture.date("2026-06-19 09:00")
  private static let after = Fixture.date("2026-06-19 10:00")

  func testEachOperationIsAcceptedOnlyWhileItCanStillTakeEffect() throws {
    let ofHeld: [String: PlannedRun.Status] = [
      "skip": .skipped, "start": .started, "reschedule": .held,
    ]
    try assertOperations(
      on: .planned, at: Self.before,
      accepts: ["hold": .held, "skip": .skipped, "start": .started, "reschedule": .planned])
    try assertOperations(on: .planned, at: Self.after, accepts: [:])
    try assertOperations(
      on: .held, at: Self.before, accepts: ofHeld.merging(["release": .planned]) { $1 })
    try assertOperations(
      on: .held, at: Self.after, accepts: ofHeld.merging(["release": .started]) { $1 })
    try assertOperations(on: .skipped, at: Self.before, accepts: ["release": .planned])
    try assertOperations(on: .skipped, at: Self.after, accepts: [:])
    try assertOperations(on: .started, at: Self.before, accepts: [:])
  }

  private func assertOperations(
    on status: PlannedRun.Status, at now: Date, accepts results: [String: PlannedRun.Status],
    line: UInt = #line
  ) throws {
    let operations: [String: Operation] = [
      "hold": { try $0.hold(now: now) }, "release": { _ = try $0.release(now: now) },
      "skip": { try $0.skip(now: now) }, "start": { try $0.start(now: now) },
      "reschedule": { try $0.reschedule(to: now + 60, now: now) },
    ]
    let planned = PlannedRun(scheduledAt: Self.time, status: status)
    for (name, operation) in operations {
      if let result = results[name] {
        var changed = planned
        try operation(&changed)
        XCTAssertEqual(changed.status, result, name, line: line)
      } else {
        assertRefused(planned, name, line: line, operation)
      }
    }
  }

  func testReleasingAHeldRunTellsWhetherToStartItAtOnce() throws {
    var planned = PlannedRun(scheduledAt: Self.time)
    try planned.hold(now: Self.before)
    XCTAssertFalse(try planned.release(now: Self.before))
    XCTAssertFalse(planned.isChanged)

    try planned.hold(now: Self.before)
    XCTAssertTrue(try planned.release(now: Self.after))
  }

  func testAMovedRunIsJudgedByItsNewTime() throws {
    var planned = PlannedRun(scheduledAt: Self.time)
    try planned.reschedule(to: Self.after, now: Self.before)
    XCTAssertEqual(planned.startsAt, Self.after)
    XCTAssertEqual(planned.scheduledAt, Self.time)
    try planned.hold(now: Self.time)
    XCTAssertFalse(try planned.release(now: Self.time))
    try planned.hold(now: Self.time)
    assertRefused(planned) { try $0.reschedule(to: Self.before, now: Self.time) }

    try planned.reschedule(to: Self.time, now: Self.before)
    XCTAssertEqual(planned, PlannedRun(scheduledAt: Self.time, status: .held), "保留は続く")
  }
}
