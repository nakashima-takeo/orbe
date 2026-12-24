import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 先の予定の一覧と、一覧のとおりの起動。時刻は 2027-01-15（金）の UTC で書く。
///
/// 壊れると何が起きるか: 毎週や毎月のジョブが、記録も残さずに起動しない。休業日にした日に起動する。定義を直した後も、古い予定が
/// 一覧に出続ける。
extension JobRunnerTests {
  /// 次に評価する時刻は 1 日先までしか計算しないので、それより先の予定は、途中の評価をつないで起動する。
  func testATimeDaysAheadIsListedAndStarts() throws {
    var now = Self.at("08:00")
    openRunner { now }
    try register(
      "job", ["triggers": [JobStoreTests.schedule("night")]], steps: [Self.shell("a", "true")])

    XCTAssertEqual(
      try runner.plannedRuns().map(\.run.scheduledAt), [JobStoreTests.hours(86)], "月曜 22:00 の 1 件")
    for hours in [24.0, 48, 72, 86] {
      now = JobStoreTests.hours(hours)
      runner.tick()
    }

    XCTAssertEqual(try settledHistory("job"), ["night 22:00Z succeeded"])
  }

  /// 受け付ける順が崩れると、「すべて補完」の回が古い順に動かず、`cancelPrevious` のジョブでは、古い回が新しい回を中断する。
  func testTimesOfSeveralTriggersAreListedAndStartInOrder() throws {
    var now = Self.at("08:00")
    openRunner { now }
    let triggers = [
      Self.hourly("hour", misfire: "catchUpAll"),
      Self.hourly("half", from: "00:30", misfire: "catchUpAll"),
    ]
    try register("job", ["triggers": triggers], steps: [Self.shell("a", "true")])

    XCTAssertEqual(
      try runner.plannedRuns(within: 2 * 3600).map(\.key.trigger.trigger),
      ["half", "hour", "half", "hour"])
    now = Self.at("10:10")
    runner.tick()

    XCTAssertEqual(
      try settledHistory("job"),
      [
        "half 08:30Z succeeded", "hour 09:00Z succeeded", "half 09:30Z succeeded",
        "hour 10:00Z succeeded",
      ])
  }

  /// 予定にある回への変更は残り、無くなった回への変更は効かない。
  func testChangingTheCalendarOrTheJobChangesTheListAtOnce() throws {
    openRunner { Self.at("08:00") }
    func register(at times: [String]) throws {
      let rule: JobFields = ["kind": "everyBusinessDay", "at": times]
      let trigger: JobFields = ["id": "daily", "kind": "schedule", "calendar": "jp", "rule": rule]
      try self.register("job", ["triggers": [trigger]], steps: [Self.shell("a", "true")])
    }
    func list() throws -> [PlannedRun] { try runner.plannedRuns(within: 5 * 24 * 3600).map(\.run) }
    let calendar = try runner.setCalendar(JobStoreTests.calendar("jp"), basedOn: nil)
    try register(at: ["09:00"])
    let friday = PlannedRun(scheduledAt: Self.at("09:00"))
    let monday = PlannedRun(scheduledAt: Self.at("81:00"), status: .held)
    let tuesday = PlannedRun(scheduledAt: Self.at("105:00"), status: .held)
    let heldTuesday = planned("job", "105:00", trigger: "daily")
    for key in [planned("job", "81:00", trigger: "daily"), heldTuesday] { try runner.hold(key) }
    XCTAssertEqual(try list(), [friday, monday, tuesday])

    _ = try runner.setCalendar(
      JobStoreTests.calendar("jp", ["closedDays": ["2027-01-19"]]), basedOn: calendar)

    XCTAssertEqual(try list(), [friday, monday])
    XCTAssertThrowsError(try runner.release(heldTuesday)) {
      XCTAssertEqual($0 as? JobStoreError, .notFound)
    }

    try register(at: ["09:00", "10:00"])

    XCTAssertEqual(
      try list(),
      [
        friday, PlannedRun(scheduledAt: Self.at("10:00")), monday,
        PlannedRun(scheduledAt: Self.at("82:00")),
      ])
  }
}
