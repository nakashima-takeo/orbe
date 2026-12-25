import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// きっかけの問題の知らせ。
///
/// 壊れると何が起きるか: ジョブがもう起動しないのに、利用者が気づかない。通信の途切れのたびに知らせが出て、本当の問題が埋もれる。
extension JobRunnerTests {
  /// すぐに直る失敗は知らせない。続いた失敗は、Orbe を開き直しても 1 回だけ知らせ、直ってからまた続けば、もう一度知らせる。
  func testOnlyALastingFailureOfTheWatchCommandIsNoticedOnce() throws {
    var now = Self.at("08:00")
    openRunner { now }
    var noticed = recordNotices()
    try register("job", ["triggers": [watch()]], steps: [Self.shell("a", "true")])
    func fail(_ count: Int) {
      for _ in 0..<count {
        check()
        now += 60
      }
    }
    fail(2)
    XCTAssertEqual(noticed.take(), [])
    fail(1)
    XCTAssertEqual(noticed.take(), ["監視失敗 job"])
    fail(1)
    runner.close()
    openRunner { now }
    noticed = recordNotices()
    fail(1)
    XCTAssertEqual(noticed.take(), [])

    try write("1")
    fail(1)
    XCTAssertEqual(runner.triggerProblemNotices, [])
    try FileManager.default.removeItem(atPath: path("value"))
    fail(3)
    XCTAssertEqual(noticed.take(), ["監視失敗 job"])
  }

  /// `when` の誤りは、同じ内容のできごとなら必ずまた起きるので、1 回目で知らせる。同じ理由では、`when` を計算できるできごとが間に
  /// 無い限り繰り返さない。保存できなければ、起きなかったことになるので知らせない。
  func testAConditionErrorIsNoticedOncePerReason() throws {
    openRunner()
    let noticed = recordNotices()
    try register(
      "job", ["triggers": [Self.event(["when": "trigger.payload.n > 1"])]],
      steps: [Self.shell("a", "true")])
    let text = JSONValue.object(["n": .string("x")])

    try blockSaving()
    XCTAssertThrowsError(try emit(text))
    XCTAssertEqual(noticed.take(), [])
    try unblockSaving()
    _ = try emit(text)
    XCTAssertEqual(noticed.take(), ["条件の誤り job"])
    _ = try emit(text)
    XCTAssertEqual(noticed.take(), [])
    _ = try emit()
    XCTAssertEqual(noticed.take(), ["条件の誤り job"], "別の理由")
    _ = try emit(.object(["n": .number(1)]))
    XCTAssertEqual(runner.triggerProblemNotices, [])
    _ = try emit(text)
    XCTAssertEqual(noticed.take(), ["条件の誤り job"])
  }

  func testAConditionErrorIsNoticedLikeAFailedRun() throws {
    openRunner()
    let noticed = recordNotices()
    for notify in ["none", "waitingOnly", "onFailure", "always"] {
      try register(
        notify, ["triggers": [Self.event(["when": "trigger.payload.n > 1"])], "notify": notify],
        steps: [Self.shell("a", "true")])
    }

    _ = try emit()

    XCTAssertEqual(noticed.take(), ["条件の誤り always", "条件の誤り onFailure"])
    XCTAssertEqual(runner.triggerProblemNotices.count, 2)
  }

  /// 止めたときに、`notify` によらず 1 回だけ知らせる。再開すれば、問題ではなくなる。
  func testAStoppedTriggerIsNoticedWhateverNotifySays() throws {
    let now = Self.at("08:00")
    openRunner { now }
    let noticed = recordNotices()
    for notify in ["none", "waitingOnly", "onFailure", "always"] {
      try register(
        notify,
        ["triggers": [Self.event()], "concurrency": ["kind": "queue"], "notify": notify],
        steps: [Self.shell("a", "true", ["when": "trigger.payload == 1"])])
    }
    for _ in 0..<100 { _ = try emit() }
    _ = noticed.take()

    for _ in 0..<2 { _ = try emit() }

    XCTAssertEqual(
      noticed.take(), ["起動停止 always", "起動停止 none", "起動停止 onFailure", "起動停止 waitingOnly"])
    XCTAssertEqual(runner.triggerProblemNotices.count, 4)
    try runner.setEnabled(true, JobStoreTests.key("always"))
    XCTAssertEqual(
      runner.triggerProblemNotices.map(\.name).sorted(), ["none", "onFailure", "waitingOnly"])
  }
}
