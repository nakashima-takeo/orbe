import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

extension JobStoreTests {
  private struct Ended {
    let status: JobRunStatus
    var startedAt: Date? = base
    let endedAt: Date
  }

  private func record(_ runs: [Ended], of job: JobDefinition, in store: JobStore) throws {
    for ended in runs {
      var runner = StoredJobRunner(store, now: Self.base)
      let run = try runner.start(job)
      try store.perform {
        try $0.db.run(
          """
          UPDATE runs SET status = ?1, started_at = ?2, ended_at = ?3, waiting_since = NULL,
            stage = CASE WHEN ?2 IS NOT NULL THEN 'begun' WHEN ?1 = 'skipped' THEN 'dismissed'
              ELSE 'expired' END
            WHERE id = ?4
          """,
          [
            .text(ended.status.rawValue), .optional(ended.startedAt), .date(ended.endedAt),
            .uuid(run),
          ])
      }
    }
  }

  func testAJobIsFailedWhileItsLastResultIsAFailure() throws {
    let store = openStore()
    let (one, two, three) = (Self.hours(1), Self.hours(2), Self.hours(3))
    let runs: [String: [Ended]] = [
      "none": [],
      "failed": [.init(status: .succeeded, endedAt: one), .init(status: .failed, endedAt: two)],
      "fixed": [.init(status: .failed, endedAt: one), .init(status: .succeeded, endedAt: two)],
      "cancelled": [
        .init(status: .failed, endedAt: one), .init(status: .cancelled, endedAt: two),
        .init(status: .skipped, startedAt: nil, endedAt: three),
      ],
      "expired": [
        .init(status: .succeeded, endedAt: one),
        .init(status: .failed, startedAt: nil, endedAt: two),
      ],
      "recovered": [
        .init(status: .failed, startedAt: nil, endedAt: one),
        .init(status: .succeeded, endedAt: two),
      ],
    ]
    for (id, runs) in runs {
      let job = try Self.define(id)
      try register(job, in: store)
      try record(runs, of: job, in: store)
    }

    XCTAssertEqual(
      Dictionary(uniqueKeysWithValues: try store.jobStates().map { ($0.key.id, $0.failedAt) }),
      [
        "none": nil, "failed": two, "fixed": nil, "cancelled": one, "expired": two,
        "recovered": nil,
      ])
  }

  func testTheNameIsReadEvenIfTheRestOfTheDefinitionIsNot() throws {
    let store = openStore()
    let night: JobFields = ["triggers": [Self.schedule("night", calendar: "jp")]]
    _ = try store.setCalendar(Self.calendar("jp"), basedOn: nil, now: Self.base)
    for (id, fields) in [
      ("named", ["name": "夜間テスト"]), ("unnamed", night), ("broken", [:]), ("typed", [:]),
      ("partial", [:]),
    ] {
      try register(Self.define(id, fields), in: store)
    }
    try store.setEnabled(false, Self.key("unnamed"), now: Self.base)
    try store.perform {
      try $0.db.exec(
        """
        UPDATE jobs SET definition_json = '{' WHERE id = 'broken';
        UPDATE jobs SET definition_json = '{"name": 1}' WHERE id = 'typed';
        UPDATE jobs SET definition_json = '{"name": "残る名前"}' WHERE id = 'partial';
        """)
    }

    let states = Dictionary(uniqueKeysWithValues: try store.jobStates().map { ($0.key.id, $0) })

    XCTAssertEqual(states["named"]?.name, "夜間テスト")
    XCTAssertEqual(states["partial"]?.name, "残る名前")
    for id in ["unnamed", "broken", "typed"] {
      XCTAssertNil(try XCTUnwrap(states[id]).name, id)
    }
    XCTAssertEqual(states.values.filter { !$0.isEnabled }.map(\.key.id), ["unnamed"])
    XCTAssertEqual(states.values.filter(\.hasSchedule).map(\.key.id), ["unnamed"])
  }

  func testTheLastEndCountsEveryRunThatStarted() throws {
    let store = openStore()
    let callee = try Self.define("callee")
    let caller = try Self.define(
      "caller", steps: [["id": "call", "kind": "subjob", "job": "callee"]])
    let waited = try Self.define("waited")
    for job in [callee, caller, waited] { try register(job, in: store) }
    try record([.init(status: .cancelled, endedAt: Self.hours(1))], of: callee, in: store)
    try record(
      [.init(status: .failed, startedAt: nil, endedAt: Self.hours(1))], of: waited, in: store)
    var runner = StoredJobRunner(store, now: Self.hours(2))
    let parent = try runner.start(caller)
    let child = try runner.start(callee, calledBy: StepAddress(run: parent, step: "call"))
    try runner.finish(child, "a", StepAttemptEnd(succeeded: false))

    XCTAssertEqual(
      try store.lastRunEnds(),
      [Self.key("callee"): Self.hours(2), Self.key("caller"): Self.hours(2)])
    let failed = try store.jobStates().filter { $0.failedAt == Self.hours(2) }
    XCTAssertEqual(failed.map(\.key.id), ["caller"], "呼ばれた実行の失敗は、呼んだ側で示す")
  }
}
