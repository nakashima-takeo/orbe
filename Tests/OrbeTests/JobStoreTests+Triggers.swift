import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 予定を評価し終えた時刻と、予定の回への変更と、できごとの状態。
extension JobStoreTests {
  private func rewrite(
    _ store: JobStore, _ job: JobDefinition, at now: Date, _ line: UInt = #line
  ) throws {
    let version = try XCTUnwrap(store.jobs().first { $0.key.id == job.id }?.version, line: line)
    _ = try store.setJob(job, in: Self.workspace, basedOn: version, now: now)
  }

  // MARK: - できごとの状態

  private static let watched: JobFields = [
    "id": "watched", "kind": "watchCommand", "shell": "date", "intervalSeconds": 60,
    "on": "outputChanged",
  ]

  /// 63 段の入れ子。オブジェクトに入れると、付帯情報として受け付ける上限の 64 段になる。
  private static let nested = (1..<63).reduce(JSONValue.array([.null])) { value, _ in
    .array([value])
  }

  private static let busy = EventTriggerState(
    stop: .init(at: hours(1), reason: "started 100 times in 10 minutes"), launchedAt: hours(1),
    pending: PendingEvent(
      firstAt: base, lastAt: hours(1), payload: .object(["n": .number(1.5), "a": nested]),
      mayBeOwnChange: true),
    repeats: .init(count: 3, since: base), conditionError: "cannot compare",
    lastCheck: WatchCheck(
      at: hours(1), succeeded: false, exitCode: 2, reason: "exited with 2", outputDigest: "ab",
      failures: 4, isFollowedByRun: true))

  private func registerEvents(in store: JobStore) throws -> JobKey {
    let key = try register(
      Self.define("job", ["triggers": [Self.event("e"), Self.watched]]), in: store)
    try store.save(
      JobStateChanges(triggers: [
        TriggerAddress(job: key, trigger: "e"): Self.busy,
        TriggerAddress(job: key, trigger: "watched"): Self.busy,
      ]), now: Self.hours(1))
    return key
  }

  func testEventStatesSurviveReopening() throws {
    var store = openStore()
    let key = try registerEvents(in: store)
    store.close()
    store = openStore()
    XCTAssertEqual(try store.eventStates(of: key), ["e": Self.busy, "watched": Self.busy])
  }

  /// 内容を変えたきっかけだけを始め直す。起動の間隔は守り、同じコマンドなら前回の結果と比べ続ける。
  func testChangingATriggerRestartsIt() throws {
    let store = openStore()
    let key = try registerEvents(in: store)
    let slower = Self.watched.merging(["intervalSeconds": 120]) { $1 }
    try rewrite(
      store, Self.define("job", ["triggers": [Self.event("e"), slower]]), at: Self.hours(2))
    XCTAssertEqual(
      try store.eventStates(of: key),
      [
        "e": Self.busy,
        "watched": EventTriggerState(launchedAt: Self.hours(1), lastCheck: Self.busy.lastCheck),
      ])

    let other = slower.merging(["shell": "uptime"]) { $1 }
    try rewrite(
      store, Self.define("job", ["triggers": [Self.event("e"), other]]), at: Self.hours(2))
    XCTAssertEqual(
      try store.eventStates(of: key)["watched"], EventTriggerState(launchedAt: Self.hours(1)))
  }

  /// 有効なジョブを有効にする操作は、止まったきっかけだけを始め直す。無効だった間のできごとでは起動しない。
  func testEnablingRestartsStoppedTriggers() throws {
    let store = openStore()
    let key = try registerEvents(in: store)
    let waiting = EventTriggerState(pending: Self.busy.pending)
    let restarted = EventTriggerState(launchedAt: Self.hours(1))
    try store.save(
      JobStateChanges(triggers: [TriggerAddress(job: key, trigger: "e"): waiting]),
      now: Self.hours(1))

    try store.setEnabled(true, key, now: Self.hours(2))
    XCTAssertEqual(try store.eventStates(of: key), ["e": waiting, "watched": restarted])

    try store.setEnabled(false, key, now: Self.hours(2))
    try store.setEnabled(true, key, now: Self.hours(3))
    XCTAssertEqual(
      try store.eventStates(of: key), ["e": EventTriggerState(), "watched": restarted])
  }

  // MARK: - 評価し終えた時刻

  /// 加えたきっかけと内容を変えたきっかけは、過ぎた予定を補完しない。変えていないきっかけの、起動できなかった回は失わない。
  func testOnlyAddedOrChangedTriggersSkipThePastTimes() throws {
    let store = openStore()
    let key = try register(
      Self.define("job", ["triggers": [Self.schedule("same"), Self.schedule("changed")]]),
      in: store)
    XCTAssertEqual(try store.evaluations(of: key), ["same": Self.base, "changed": Self.base])

    try rewrite(
      store,
      Self.define(
        "job",
        [
          "name": "renamed",
          "triggers": [
            Self.schedule("same"), Self.schedule("changed", at: "10:00"), Self.schedule("added"),
          ],
        ]), at: Self.hours(1))

    XCTAssertEqual(
      try store.evaluations(of: key),
      ["same": Self.base, "changed": Self.hours(1), "added": Self.hours(1)])
  }

  /// 止めていた間の予定は補完しない。既に有効なジョブを有効にしても、起動できなかった回は失わない。
  func testOnlyReenablingAJobSkipsThePastTimes() throws {
    let store = openStore()
    let key = try register(Self.define("job", ["triggers": [Self.schedule("night")]]), in: store)

    try store.setEnabled(true, key, now: Self.hours(1))
    XCTAssertEqual(try store.evaluations(of: key), ["night": Self.base])

    try store.setEnabled(false, key, now: Self.hours(2))
    try store.setEnabled(true, key, now: Self.hours(3))
    XCTAssertEqual(try store.evaluations(of: key), ["night": Self.hours(3)])
  }

  /// カレンダーを変えると、それを参照するきっかけだけが、過ぎた予定を補完しない。定義を読めないジョブは、参照しているものとして扱う。
  func testChangingACalendarSkipsThePastTimesOfTheTriggersThatUseIt() throws {
    var store = openStore()
    let triggers = [Self.schedule("jp", calendar: "jp"), Self.schedule("local"), Self.event("e")]
    let key = try register(Self.define("job", ["triggers": triggers]), in: store)
    let unreadable = try register(Self.define("old", ["triggers": triggers]), in: store)
    store.close()
    try rewriteDatabase("UPDATE jobs SET definition_json = '{}' WHERE id = 'old'")
    store = openStore()

    _ = try store.setCalendar(Self.calendar("jp"), basedOn: nil, now: Self.hours(1))

    XCTAssertEqual(
      try store.evaluations(of: key), ["jp": Self.hours(1), "local": Self.base, "e": Self.base])
    XCTAssertEqual(
      try store.evaluations(of: unreadable),
      ["jp": Self.hours(1), "local": Self.hours(1), "e": Self.base])
  }

  /// Mac の時計が戻っても、評価し終えた予定を、もう一度起動しない。
  func testTheEvaluatedTimeNeverGoesBack() throws {
    let store = openStore()
    let key = try register(Self.define("job", ["triggers": [Self.schedule("night")]]), in: store)
    let night = TriggerAddress(job: key, trigger: "night")
    try store.save(JobStateChanges(evaluations: [night: Self.hours(2)]), now: Self.hours(2))

    try store.save(JobStateChanges(evaluations: [night: Self.hours(1)]), now: Self.hours(1))

    XCTAssertEqual(try store.evaluations(of: key), ["night": Self.hours(2)])
  }

  // MARK: - 予定の回への変更

  /// 元の日時と変更後の日時がどちらも過ぎるまでは残る。早く消すと、変更した回が起動しないか、2 度起動する。
  func testAPlannedRunChangeLastsUntilItNoLongerMatters() throws {
    let store = openStore()
    let key = try register(Self.define("job", ["triggers": [Self.schedule("night")]]), in: store)
    let night = TriggerAddress(job: key, trigger: "night")
    func planned(_ runs: [PlannedRun]) -> [PlannedRunKey: PlannedRun] {
      Dictionary(
        uniqueKeysWithValues: runs.map {
          (PlannedRunKey(trigger: night, scheduledAt: $0.scheduledAt), $0)
        })
    }
    let postponed = PlannedRun(scheduledAt: Self.hours(1), movedTo: Self.hours(9))
    let advanced = PlannedRun(scheduledAt: Self.hours(8), movedTo: Self.hours(2))
    let held = PlannedRun(scheduledAt: Self.hours(3), status: .held)
    let skipped = PlannedRun(scheduledAt: Self.hours(4), status: .skipped)
    let released = PlannedRun(scheduledAt: Self.hours(7), status: .held)
    try store.save(
      JobStateChanges(plannedRuns: planned([postponed, advanced, held, skipped, released])),
      now: Self.base)

    try store.save(
      JobStateChanges(
        plannedRuns: planned([PlannedRun(scheduledAt: released.scheduledAt)]),
        evaluations: [night: Self.hours(5)]), now: Self.hours(5))
    XCTAssertEqual(try store.plannedRuns(of: key), planned([postponed, advanced, held]))

    try store.save(JobStateChanges(evaluations: [night: Self.hours(9)]), now: Self.hours(9))
    XCTAssertEqual(try store.plannedRuns(of: key), planned([held]), "保留は、解除するまで残る")
  }

  /// きっかけの内容を変えても残り、種類が変わるか、きっかけが無くなると消える。無くなった後に届いた変更は、誤りにせず捨てる。
  func testPlannedRunChangesLastAsLongAsTheirTrigger() throws {
    let store = openStore()
    let key = try register(
      Self.define("job", ["triggers": ["kept", "retyped", "removed"].map { Self.schedule($0) }]),
      in: store)
    let changes = Dictionary(
      uniqueKeysWithValues: ["kept", "retyped", "removed"].map {
        (
          PlannedRunKey(
            trigger: TriggerAddress(job: key, trigger: $0), scheduledAt: Self.hours(9)),
          PlannedRun(scheduledAt: Self.hours(9), status: .held)
        )
      })
    try store.save(JobStateChanges(plannedRuns: changes), now: Self.base)

    try rewrite(
      store,
      Self.define(
        "job", ["triggers": [Self.schedule("kept", at: "10:00"), Self.event("retyped")]]),
      at: Self.hours(1))
    XCTAssertEqual(try store.plannedRuns(of: key).keys.map(\.trigger.trigger), ["kept"])

    let late = changes.filter { $0.key.trigger.trigger == "removed" }
    try store.save(JobStateChanges(plannedRuns: late), now: Self.hours(1))
    XCTAssertEqual(try store.plannedRuns(of: key).keys.map(\.trigger.trigger), ["kept"])
  }
}
