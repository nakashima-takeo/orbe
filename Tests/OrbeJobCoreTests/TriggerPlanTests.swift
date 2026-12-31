import OrbeJobCore
import XCTest

final class TriggerPlanTests: XCTestCase {
  private func hourly(
    misfire: String = "coalesceLatest", changes: [PlannedRun] = [], evaluatedAt: String,
    timeZone: TimeZone? = Fixture.tokyo, localTimeZone: TimeZone = Fixture.newYork
  ) throws -> TriggerPlan {
    let trigger = Fixture.trigger(
      "hourly", "schedule",
      [
        "rule": ["kind": "interval", "minutes": 60, "from": "2026-06-19T00:00:00+09:00"],
        "misfire": ["kind": misfire],
      ])
    let schedules = try Fixture.define(Fixture.job(["triggers": [trigger]])).triggers.compactMap {
      if case .schedule(let schedule) = $0.source { schedule } else { nil }
    }
    return TriggerPlan(
      try XCTUnwrap(schedules.first), calendar: JobCalendar(timeZone: timeZone),
      localTimeZone: localTimeZone, changes: changes, evaluatedAt: Self.at(evaluatedAt))
  }

  private static func at(_ time: String) -> Date { Fixture.date("2026-06-19 \(time)") }

  private static func run(
    _ time: String, _ status: PlannedRun.Status = .planned, movedTo: String? = nil
  ) -> PlannedRun {
    PlannedRun(scheduledAt: at(time), status: status, movedTo: movedTo.map(at))
  }

  func testDueOccurrencesStartAsTheirChangesAndThePolicySay() throws {
    let skipped = Self.run("08:00", .skipped)
    let late = Self.run("14:00", movedTo: "11:30")
    let overlapping = Self.run("05:00", movedTo: "12:00")
    let changes = [
      Self.run("07:00", .started), skipped, Self.run("09:00", .held), late, overlapping,
      Self.run("10:00", movedTo: "13:00"),
    ]
    let cases: [(String, [PlannedRun])] = [
      ("coalesceLatest", [skipped, late, overlapping, Self.run("12:00")]),
      ("skip", [skipped, overlapping, Self.run("12:00")]),
      (
        "catchUpAll",
        [skipped, Self.run("11:00"), late, overlapping, Self.run("12:00")]
      ),
    ]
    for (misfire, expected) in cases {
      let plan = try hourly(misfire: misfire, changes: changes, evaluatedAt: "06:30")
      XCTAssertEqual(plan.due(at: Self.at("12:00")), expected, misfire)
    }
  }

  func testTheNextStartIsTheEarliestOccurrenceThatWillStart() throws {
    let month: TimeInterval = 30 * 24 * 3600
    func next(_ changes: [PlannedRun], within period: TimeInterval = month) throws -> Date? {
      try hourly(changes: changes, evaluatedAt: "09:00").nextStart(
        at: Self.at("09:30"), within: period)
    }
    XCTAssertEqual(try next([]), Self.at("10:00"))
    XCTAssertEqual(
      try next([
        Self.run("10:00", .skipped), Self.run("11:00", .held), Self.run("12:00", .started),
        Self.run("13:00", movedTo: "15:30"),
      ]), Self.at("14:00"))
    XCTAssertEqual(try next([Self.run("20:00", movedTo: "09:45")]), Self.at("09:45"))
    XCTAssertNil(try next([], within: 60))

    let skipped = (10..<72).map { hour in
      PlannedRun(scheduledAt: Self.at("00:00") + Double(hour) * 3600, status: .skipped)
    }
    XCTAssertEqual(try next(skipped), Self.at("00:00") + 72 * 3600)
  }

  func testThePlanShowsEveryRemainingOccurrenceWithItsChange() throws {
    let overdue = Self.run("09:00", .held)
    let gone = Self.run("10:30", .held)
    let plan = try hourly(
      changes: [
        overdue, gone, Self.run("10:00", .skipped), Self.run("11:00", movedTo: "13:30"),
        Self.run("12:00", movedTo: "16:00"), Self.run("20:00", .started, movedTo: "12:30"),
      ], evaluatedAt: "09:00")

    XCTAssertEqual(
      plan.upcoming(at: Self.at("09:30"), through: Self.at("14:00")),
      [
        Self.run("10:00", .skipped), Self.run("20:00", .started, movedTo: "12:30"),
        Self.run("13:00"), Self.run("11:00", movedTo: "13:30"), Self.run("14:00"),
      ])
    XCTAssertEqual(plan.overdue(at: Self.at("09:30")), [overdue])
    XCTAssertNil(plan.run(scheduledAt: gone.scheduledAt))
    XCTAssertEqual(plan.run(scheduledAt: Self.at("23:00")), Self.run("23:00"))
  }

  func testAskingForAnOccurrenceAtTheStartOfTheCommonEraIsAnswered() throws {
    let plan = try hourly(evaluatedAt: "08:00", timeZone: .gmt)

    XCTAssertNil(plan.run(scheduledAt: .distantPast))
  }

  func testWhenTheClockGoesBackTheEvaluatedOccurrencesStayInThePast() throws {
    let held = Self.run("11:00", .held)
    let plan = try hourly(misfire: "catchUpAll", changes: [held], evaluatedAt: "12:00")
    let now = Self.at("09:30")

    XCTAssertEqual(plan.due(at: now), [])
    XCTAssertEqual(plan.upcoming(at: now, through: Self.at("13:00")), [Self.run("13:00")])
    XCTAssertEqual(plan.overdue(at: now), [held])
  }

  func testThePayloadNamesTheOriginalTimeInTheTimeZoneOfTheSchedule() throws {
    let cases: [(TimeZone?, String)] = [
      (Fixture.tokyo, "2026-06-19T09:00:00+09:00"),
      (nil, "2026-06-18T20:00:00-04:00"),
      (.gmt, "2026-06-19T00:00:00Z"),
    ]
    for (timeZone, expected) in cases {
      let plan = try hourly(evaluatedAt: "08:00", timeZone: timeZone)
      XCTAssertEqual(
        plan.payload(of: Self.run("09:00", movedTo: "10:15")),
        .object(["scheduledAt": .string(expected)]))
    }
  }
}
