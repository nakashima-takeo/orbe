import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 予定による起動と、予定の回への操作。時刻は 2027-01-15（金）の UTC で書く。
///
/// 壊れると何が起きるか: 予定の時刻にジョブが起動しない。Orbe の終了やスリープをまたぐと、同じ回が 2 度起動するか、失われる。保留や
/// スキップをした回が起動する。人が起動した実行を、それより古い予定が中断する。
extension JobRunnerTests {
  // MARK: - 予定の時刻

  /// 登録した後も、時刻を変えた後も、ほかに何も起きなくても、時刻が来れば起動する。
  func testAJobStartsWhenItsTimeComesWithoutAnyOtherEvent() throws {
    // 時刻が来る前に操作を終えられるように、操作の間は時計を止める。
    var (stopped, resumedAt): (Date, Date?) = (Self.at("09:00") - 1, nil)
    openRunner {
      resumedAt.map { stopped + Date().timeIntervalSince($0) } ?? stopped
    }
    try register("job", ["triggers": [Self.hourly()]], steps: [Self.shell("a", "true")])

    resumedAt = Date()
    pumpMain(until: { (try? history("job").count) == 1 }, "予定の時刻に起動しない")

    (stopped, resumedAt) = (Self.at("09:30"), nil)
    try runner.reschedule(planned("job", "10:00"), to: stopped + 1)
    resumedAt = Date()
    pumpMain(until: { (try? history("job").count) == 2 }, "変えた時刻に起動しない")

    XCTAssertEqual(
      try settledHistory("job"), ["hourly 09:00Z succeeded", "hourly 10:00Z succeeded"])
  }

  /// 終了を始めた後に時刻の来た回も、次の起動で扱う。すべて補完の回は、`concurrency` が `skip` でも、1 つも見送らない。
  func testTimesMissedWhileOrbeWasClosedAreMadeUpExactlyOnce() throws {
    var now = Self.at("08:00")
    openRunner { now }
    for misfire in ["catchUpAll", "coalesceLatest"] {
      try register(
        misfire, ["triggers": [Self.hourly(misfire: misfire)]], steps: [Self.shell("a", "true")])
    }
    now = Self.at("09:00")
    runner.tick()
    XCTAssertEqual(try history("catchUpAll").count, 1, "前提: 時刻の来ている回は、`tick` の中で起動する")
    _ = try settledHistory("catchUpAll")

    _ = runner.beginShutdown()
    now = Self.at("10:00")
    runner.tick()
    XCTAssertEqual(try history("catchUpAll").count, 1, "終了を始めた後に起動している")
    runner.close()

    now = Self.at("12:30")
    openRunner { now }
    pumpMain(until: { ((try? history("catchUpAll").count) ?? 0) > 1 }, "起動しない")
    let all = ["09:00Z", "10:00Z", "11:00Z", "12:00Z"].map { "hourly \($0) succeeded" }
    XCTAssertEqual(try settledHistory("catchUpAll"), all)
    XCTAssertEqual(try history("coalesceLatest"), [all[0], all[3]])
    runner.close()

    openRunner { now }
    runner.tick()
    XCTAssertEqual(try history("catchUpAll"), all, "もう一度起動している")
  }

  /// 起動した実行と、どこまで評価したかの、どちらか一方だけが残ると、同じ回が 2 度起動するか、失われる。
  func testATimeThatCannotBeSavedStartsOnceItCan() throws {
    for table in ["runs", "triggers"] {
      var now = Self.at("08:00")
      openRunner(isTimed: true) { now }
      let job = "blocked-\(table)"
      try register(job, ["triggers": [Self.hourly()]], steps: [Self.shell("a", "true")])
      let events = ["INSERT", "UPDATE"]
      for event in events {
        try execute(
          "CREATE TRIGGER block_\(event) BEFORE \(event) ON \(table)"
            + " BEGIN SELECT RAISE(ABORT, 'full'); END")
      }
      now = Self.at("09:00")

      runner.tick()
      clock.advance(by: JobRunner.saveRetryInterval)

      XCTAssertEqual(try history(job), [], table)
      XCTAssertThrowsError(
        try runner.setEnabled(false, JobStoreTests.key(job)), "\(table): 時刻の来ていた回が失われる")

      for event in events { try execute("DROP TRIGGER block_\(event)") }
      clock.advance(by: JobRunner.saveRetryInterval)
      XCTAssertEqual(try settledHistory(job), ["hourly 09:00Z succeeded"], table)
      runner.close()
    }
  }

  /// 保存に失敗した後、やり直す前に届いた操作が拒否されても、次の予定は、ほかに何も起きなくても起動する。
  func testARefusedOperationWhileRetryingDoesNotStopTheTimer() throws {
    var (stopped, resumedAt): (Date, Date?) = (Self.at("08:00"), nil)
    openRunner(isTimed: true) {
      resumedAt.map { stopped + Date().timeIntervalSince($0) } ?? stopped
    }
    // 実行が終わると、タイマーを張り直す。
    let gate = try CommandGate()
    try register("job", ["triggers": [Self.hourly()]], steps: [Self.shell("a", gate.wait)])
    try blockSaving()
    stopped = Self.at("09:00")
    runner.tick()
    XCTAssertNotNil(runner.cancelLaunchRetry, "前提: やり直しを待っている")
    try unblockSaving()

    stopped = Self.at("10:00") - 1
    XCTAssertThrowsError(try start("missing"))
    resumedAt = Date()

    pumpMain(until: { (try? history("job").count) == 2 }, "次の予定の時刻に動かない")
  }

  // MARK: - 評価の順序

  /// 時刻の来ていた回を操作より後に起動すると、`cancelPrevious` のジョブで、人が起動したばかりの実行を中断する。
  /// Orbe が開くのを待っていた操作は、過ぎた予定がまだ評価されていないうちに届く。
  func testADueTimeStartsBeforeAnOperationThatWaitedForOrbeToOpen() throws {
    var now = Self.at("08:00")
    openRunner { now }
    let gate = try CommandGate()
    try register(
      "job", ["triggers": [Self.hourly()], "concurrency": ["kind": "cancelPrevious"]],
      steps: [Self.shell("a", gate.wait)])
    runner.close()
    now = Self.at("09:00")
    var manual: UUID?

    launchRunner { now }
    runner.whenReady { manual = try? self.start("job") }
    pumpMain(until: { manual != nil }, "起動できない")
    try gate.open()

    XCTAssertEqual(try ended(XCTUnwrap(manual)).status, .succeeded)
    XCTAssertEqual(try history("job"), ["hourly 09:00Z cancelled"])
  }

  /// 待つ時間の上限を過ぎた実行を片付けずに評価すると、もう始まらない実行のために、次の回を見送る。
  func testAWaitPastItsLimitDoesNotBlockTheNextTime() throws {
    for isOperated in [false, true] {
      var now = Self.at("08:00")
      openRunner { now }
      let gate = try CommandGate("gate-\(isOperated)")
      let job = "job-\(isOperated)"
      let steps = [Self.shell("a", "true")]
      try register("blocker", ["resources": ["db"]], steps: [Self.shell("a", gate.wait)])
      try register(
        job, ["triggers": [Self.hourly()], "resources": ["db"], "waitTimeoutSeconds": 1800],
        steps: steps)
      try register("other", steps: steps)
      _ = try start("blocker")
      now = Self.at("09:00")
      runner.tick()

      now = Self.at("10:00")
      if isOperated { _ = try start("other") } else { runner.tick() }

      try gate.open()
      XCTAssertEqual(
        try settledHistory(job), ["hourly 09:00Z failed", "hourly 10:00Z succeeded"], job)
      runner.close()
    }
  }

  /// 書き換えより前の時刻の回は、起動しなくなる。先に起動しないと、ちょうど時刻の来ていた回が失われる。
  func testADueTimeStartsBeforeTheJobOrItsCalendarChanges() throws {
    var now = Self.at("08:00")
    openRunner { now }
    let calendar = try runner.setCalendar(JobStoreTests.calendar("jp"), basedOn: nil)
    let steps = [Self.shell("a", "true")]
    try register("job", ["triggers": [Self.hourly(calendar: "jp")]], steps: steps)

    now = Self.at("09:00")
    _ = try runner.setCalendar(JobStoreTests.calendar("jp"), basedOn: calendar)
    XCTAssertEqual(try settledHistory("job").last, "hourly 09:00Z succeeded")
    now = Self.at("10:00")
    try register(
      "job", ["triggers": [Self.hourly(misfire: "skip", calendar: "jp")]], steps: steps)
    XCTAssertEqual(try settledHistory("job").last, "hourly 10:00Z succeeded")
    now = Self.at("11:00")
    try runner.setEnabled(false, JobStoreTests.key("job"))
    XCTAssertEqual(try settledHistory("job").last, "hourly 11:00Z succeeded")
  }

  /// 同じ日時の 2 つの予定を 1 回にまとめると、`trigger.id` を見る条件が、片方の予定で働かない。
  /// 前の実行が終わっていないので見送った回は、履歴に残す。
  func testTwoTriggersAtTheSameTimeStartSeparately() throws {
    var now = Self.at("08:00")
    openRunner { now }
    try register(
      "job", ["triggers": [Self.hourly("first"), Self.hourly("second")]],
      steps: [Self.shell("a", "true")])
    now = Self.at("09:00")

    runner.tick()

    XCTAssertEqual(
      try settledHistory("job"), ["first 09:00Z succeeded", "second 09:00Z skipped"])
  }

  // MARK: - 起動しないジョブ

  func testJobsThatCannotStartAreNeitherListedNorOperable() throws {
    var now = Self.at("08:00")
    openRunner { now }
    let removed = UUID()
    folders[removed] = folders[Self.workspace]
    let steps = [Self.shell("a", "true")]
    for id in ["disabled", "unreadable"] {
      try register(id, ["triggers": [Self.hourly()]], steps: steps)
    }
    try register("orphan", ["triggers": [Self.hourly()]], steps: steps, in: removed)
    try registerUnchecked(
      "partial", ["triggers": [Self.hourly("no-calendar", calendar: "none"), Self.hourly()]],
      steps: steps)
    try runner.setEnabled(false, JobStoreTests.key("disabled"))
    try execute("UPDATE jobs SET definition_json = '{}' WHERE id = 'unreadable'")
    folders[removed] = nil
    let orphan = PlannedRunKey(
      trigger: TriggerAddress(job: JobKey(workspace: removed, id: "orphan"), trigger: "hourly"),
      scheduledAt: Self.at("09:00"))

    XCTAssertEqual(
      Set(try listed().map(\.schedule.address)), [planned("partial", "09:00").trigger])
    for key in [
      planned("disabled", "09:00"), planned("unreadable", "09:00"), orphan,
      planned("partial", "09:00", trigger: "no-calendar"), planned("partial", "09:30"),
    ] {
      XCTAssertThrowsError(try runner.hold(key), "\(key)") {
        XCTAssertEqual($0 as? JobStoreError, .notFound, "\(key)")
      }
    }

    now = Self.at("09:00")
    runner.tick()
    XCTAssertEqual(try settledHistory("partial"), ["hourly 09:00Z succeeded"])
    for id in ["disabled", "unreadable", "orphan"] { XCTAssertEqual(try history(id), [], id) }
  }

  // MARK: - 予定の回への操作

  /// 操作は、その回だけに、Orbe を起動し直した後も効く。スキップした回は、動かなかった理由を調べられるように、履歴に残る。
  func testOperationsChangeOnlyTheirOwnPlannedRunAcrossARestart() throws {
    var now = Self.at("08:00")
    openRunner { now }
    try register("job", ["triggers": [Self.hourly()]], steps: [Self.shell("a", "true")])
    let job = try runner.store.jobs()
    try runner.hold(planned("job", "09:00"))
    try runner.reschedule(planned("job", "10:00"), to: Self.at("11:30"))
    try runner.skip(planned("job", "12:00"))
    _ = try runner.start(planned("job", "13:00"))
    XCTAssertEqual(try settledHistory("job"), ["hourly 13:00Z succeeded"], "先行起動")
    runner.close()

    openRunner { now }

    XCTAssertEqual(try runner.store.jobs(), job)
    XCTAssertEqual(
      try listed(within: 6 * 3600).map(\.run),
      [
        PlannedRun(scheduledAt: Self.at("09:00"), status: .held),
        PlannedRun(scheduledAt: Self.at("11:00")),
        PlannedRun(scheduledAt: Self.at("10:00"), movedTo: Self.at("11:30")),
        PlannedRun(scheduledAt: Self.at("12:00"), status: .skipped),
        PlannedRun(scheduledAt: Self.at("13:00"), status: .started),
        PlannedRun(scheduledAt: Self.at("14:00")),
      ])
    var expected = ["hourly 13:00Z succeeded"]
    for (time, started) in [
      ("09:00", nil), ("10:00", nil), ("11:00", "11:00Z succeeded"), ("11:30", "10:00Z succeeded"),
      ("12:00", "12:00Z skipped"), ("13:00", nil), ("14:00", "14:00Z succeeded"),
    ] {
      now = Self.at(time)
      runner.tick()
      expected += started.map { ["hourly \($0)"] } ?? []
      XCTAssertEqual(try settledHistory("job"), expected, time)
    }

    XCTAssertNotNil(try runner.release(planned("job", "09:00")), "時刻を過ぎた保留の解除")
    XCTAssertEqual(try settledHistory("job"), expected + ["hourly 09:00Z succeeded"])
  }

  /// 起動した印だけが残ると、その回は、起動しないまま消える。人の操作は、「すべて補完」の回でも、順番を待たずに拒否する。
  func testAPlannedRunIsUnchangedWhenStartingItIsRefused() throws {
    var now = Self.at("08:00")
    openRunner { now }
    let gate = try CommandGate()
    try register(
      "job", ["triggers": [Self.hourly(misfire: "catchUpAll")]],
      steps: [Self.shell("a", gate.wait)])
    try runner.hold(planned("job", "09:00"))
    now = Self.at("09:30")
    let manual = try start("job")
    let before = try listed().map(\.run)
    XCTAssertEqual(
      before.first, PlannedRun(scheduledAt: Self.at("09:00"), status: .held), "時刻を過ぎた保留")

    XCTAssertThrowsError(try runner.release(planned("job", "09:00")))
    XCTAssertThrowsError(try runner.start(planned("job", "10:00")))

    XCTAssertEqual(try listed().map(\.run), before)
    try gate.open()
    XCTAssertEqual(try ended(manual).status, .succeeded)
    XCTAssertNotNil(try runner.release(planned("job", "09:00")))
    XCTAssertEqual(try settledHistory("job"), ["hourly 09:00Z succeeded"])
  }

  /// 評価し終えた回なので、次の評価では履歴に残せない。
  func testSkippingAnOverdueHeldRunIsRecordedOnce() throws {
    var now = Self.at("08:00")
    openRunner { now }
    try register("job", ["triggers": [Self.hourly()]], steps: [Self.shell("a", "true")])
    try runner.hold(planned("job", "09:00"))
    now = Self.at("09:00")

    try runner.skip(planned("job", "09:00"))

    XCTAssertEqual(try history("job"), ["hourly 09:00Z skipped"])
    now = Self.at("10:00")
    runner.tick()
    XCTAssertEqual(
      try settledHistory("job"), ["hourly 09:00Z skipped", "hourly 10:00Z succeeded"])
  }

  // MARK: - タイムゾーン

  /// 変わる前のタイムゾーンで今までを評価してから、切り替える。先に切り替えると、前のタイムゾーンには無かった予定が過去に現れ、直後に
  /// 起動する。
  func testATimeZoneChangeMovesOnlyTheTimesStillAhead() throws {
    var now = Self.at("02:30")
    localTimeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 9 * 3600))
    openRunner { now }
    let days = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]
    let daily: JobFields = [
      "id": "daily", "kind": "schedule", "misfire": ["kind": "catchUpAll"],
      "rule": ["kind": "weekly", "weekdays": days, "at": ["09:00", "12:15"]],
    ]
    try register("job", ["triggers": [daily]], steps: [Self.shell("a", "true")])
    // 前のタイムゾーンでは 12:15 が、新しいタイムゾーンでは 09:00 が、登録してから今までの間にある。
    now = Self.at("03:30")
    localTimeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 6 * 3600))

    NotificationCenter.default.post(name: .NSSystemTimeZoneDidChange, object: nil)

    pumpMain(until: { (try? history("job").isEmpty) == false }, "時刻の来ていた回が起動しない")
    runner.tick()
    XCTAssertEqual(try settledHistory("job"), ["daily 12:15+09:00 succeeded"])
    XCTAssertEqual(
      try listed(within: 24 * 3600).map(\.run.scheduledAt),
      [Self.at("06:15"), Self.at("27:00")])
    now = Self.at("06:15")
    runner.tick()
    XCTAssertEqual(
      try settledHistory("job"), ["daily 12:15+09:00 succeeded", "daily 12:15+06:00 succeeded"])
  }
}
