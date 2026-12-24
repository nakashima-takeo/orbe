import OrbeJobCore
import XCTest

/// 予定のきっかけ 1 つ分の予定——規則から計算した回に、保存してある変更を重ね、先の予定と、今起動する回を答える。
///
/// 壊れると何が起きるか。保留した回が起動する。時刻を変えた回か、それと同じ日時に重なった回が、起動しないまま消える。
/// 一覧に出ている予定が起動しない。
final class TriggerPlanTests: XCTestCase {
  /// 毎時 0 分のきっかけの予定。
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

  /// "HH:mm"。
  private static func at(_ time: String) -> Date { Fixture.date("2026-06-19 \(time)") }

  private static func run(
    _ time: String, _ status: PlannedRun.Status = .planned, movedTo: String? = nil
  ) -> PlannedRun {
    PlannedRun(scheduledAt: at(time), status: status, movedTo: movedTo.map(at))
  }

  /// 補完の種類は、変更の無い回にはまとめて、時刻を変えた回には 1 件ずつ効く。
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

  /// 規則を変えた後に残った、新しい予定に無い回への変更は、効かない。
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

  /// 操作で指す元の予定日時は、外から届く。紀元をまたぐ日時でも、予定に無いと答える。
  func testAskingForAnOccurrenceAtTheStartOfTheCommonEraIsAnswered() throws {
    let plan = try hourly(evaluatedAt: "08:00", timeZone: .gmt)

    XCTAssertNil(plan.run(scheduledAt: .distantPast))
  }

  /// 評価し終えた回は、もう起動しない。一覧に出すと、起動しない回を保留したり、時刻を変えたりできてしまう。
  func testWhenTheClockGoesBackTheEvaluatedOccurrencesStayInThePast() throws {
    let held = Self.run("11:00", .held)
    let plan = try hourly(misfire: "catchUpAll", changes: [held], evaluatedAt: "12:00")
    let now = Self.at("09:30")

    XCTAssertEqual(plan.due(at: now), [])
    XCTAssertEqual(plan.upcoming(at: now, through: Self.at("13:00")), [Self.run("13:00")])
    XCTAssertEqual(plan.overdue(at: now), [held])
  }

  /// 定義の中から参照されるので、形を変えると、登録済みの定義が動かなくなる。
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
