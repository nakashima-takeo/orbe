import OrbeJobCore
import OrbeTestSupport
import SQLite3
import XCTest

@testable import Orbe

/// 完了待ちと、待っている実行のまとめ取り消し。
///
/// 壊れると何が起きるか: ジョブの終わりを待つスクリプトや AI が、ジョブが終わっても、確認待ちで止まっても、いつまでも返らない。返った直後に
/// 参照しても、まだ動いていると見える。たまった実行を取り消すと、動いている実行や、ほかのジョブの一部まで止まる。
extension JobRunnerTests {
  // MARK: - 完了待ち

  /// 保存する前に知らせると、続く参照が、終わる前の内容を返す。知らせるかどうかは、コマンドの終わりを受け取る処理の中で決まるので、待たずに確かめる。
  func testEveryWaitReturnsOnceTheEndOfTheRunIsSaved() throws {
    openRunner(isTimed: true)
    for isBlocked in [false, true] {
      let gate = try CommandGate("gate-\(isBlocked)")
      try register(
        "job", steps: [Self.shell("a", "touch '\(path("ran-\(isBlocked)"))'; \(gate.wait)")])
      let run = try start("job")
      awaitFile("ran-\(isBlocked)")
      var seen: [JobRunStatus?] = []
      for _ in 0..<2 {
        try runner.wait(for: run, seconds: 3600) { _ in seen.append(try? self.stored(run).status) }
      }
      if isBlocked { try blockSaving() }

      try gate.open()
      pumpMain(until: { runner.commands.isEmpty }, "前提: コマンドの終わりが届いている")

      XCTAssertEqual(seen, isBlocked ? [] : [.succeeded, .succeeded], "保存できない: \(isBlocked)")
      guard isBlocked else { continue }
      try unblockSaving()
      clock.advance(by: JobRunner.saveRetryInterval)
      XCTAssertEqual(seen, [.succeeded, .succeeded])
    }
  }

  /// 保存できていない実行だけが待ち続ける。
  func testAWaitDoesNotDependOnOtherRunsBeingSaved() throws {
    openRunner(isTimed: true)
    let gate = try CommandGate()
    try register("saved", steps: [Self.shell("a", "true")])
    try register("unsaved", steps: [Self.shell("a", "touch '\(path("ran"))'; \(gate.wait)")])
    let saved = try start("saved")
    XCTAssertEqual(try ended(saved).status, .succeeded)
    let unsaved = try start("unsaved")
    awaitFile("ran")
    try blockSaving()
    try gate.open()
    pumpMain(until: { runner.commands.isEmpty }, "前提: コマンドの終わりが届いている")
    XCTAssertTrue(runner.isUnsaved, "前提: 終わりを保存できていない")

    let missing = UUID()
    var returned: [UUID] = []
    for run in [saved, unsaved, missing] {
      try runner.wait(for: run, seconds: 3600) { _ in returned.append(run) }
    }

    XCTAssertEqual(returned, [saved, missing])
  }

  /// 人が答えるまで進まないので、終わりと同じように返る。確認待ちにするのはハーネスのステップなので、ここでは状態を直接変える。
  func testAWaitReturnsWhileTheRunWaitsForInput() throws {
    openRunner()
    let gate = try CommandGate()
    try register("job", steps: [Self.shell("a", gate.wait)])
    let run = try start("job")
    var seen: [JobRunStatus?] = []
    func wait() throws {
      try runner.wait(for: run, seconds: 3600) { _ in seen.append(try? self.stored(run).status) }
    }

    try wait()
    XCTAssertEqual(seen, [])
    runner.advance { $0.update(run) { $0.setWaitingInput(true, "a") } }
    XCTAssertEqual(seen, [.waitingInput])
    try wait()
    XCTAssertEqual(seen, [.waitingInput, .waitingInput], "すでに確認待ちなら、すぐに返る")
  }

  /// リソースの空き待ちと保留では返らない。時間が過ぎても、実行は止まらない。
  func testAWaitGivesUpOnlyAtItsLimitAndLeavesTheRunAsItIs() throws {
    openRunner(isTimed: true)
    let gate = try CommandGate()
    let port: JobFields = ["resources": ["port"]]
    try register("running", port, steps: [Self.shell("a", gate.wait)])
    try register("queued", port, steps: [Self.shell("a", "true")])
    try register(
      "held", steps: [Self.shell("a", "true"), Self.shell("b", "true", ["dependsOn": ["a"]])])
    let runs = try ["running", "queued", "held"].map { try start($0) }
    try runner.hold(StepAddress(run: runs[2], step: "b"))
    let statuses: [JobRunStatus] = [.running, .queued, .held]
    pumpMain(until: { (try? runs.map { try stored($0).status }) == statuses }, "前提: 待っている状態")
    let limit = clock.timerNow + 60
    var timeouts: [Int: [Bool]] = [:]
    for (index, run) in runs.enumerated() {
      try runner.wait(for: run, seconds: 60) { timeouts[index, default: []].append($0) }
    }

    clock.advance(by: 59)
    XCTAssertEqual(timeouts, [:])
    clock.advance(to: limit)
    XCTAssertEqual(timeouts, [0: [true], 1: [true], 2: [true]])
    XCTAssertEqual(try runs.map { try stored($0).status }, statuses)

    try gate.open()
    XCTAssertEqual(try runs.dropLast().map { try ended($0).status }, [.succeeded, .succeeded])
    XCTAssertEqual(timeouts, [0: [true], 1: [true], 2: [true]], "時間切れの後に、終わりを重ねて知らせている")
  }

  /// 削除したジョブの実行は、終わると履歴に残らない。
  func testAWaitReturnsWhenTheRunDisappearsWithItsJob() throws {
    openRunner()
    let gate = try CommandGate()
    try register("job", steps: [Self.shell("a", "touch '\(path("ran"))'; \(gate.wait)")])
    let run = try start("job")
    awaitFile("ran")
    var result: Result<RunDetail, Error>?
    try runner.wait(for: run, seconds: 3600) { _ in
      result = Result { try self.runner.detail(of: run) }
    }

    XCTAssertTrue(try runner.delete(JobStoreTests.key("job")))
    pumpMain(until: { result != nil }, "返らない")

    XCTAssertThrowsError(try result?.get()) {
      XCTAssertEqual($0 as? JobStoreError, .notFound)
    }
  }

  /// 実行は止まり、結果はもう保存されない。
  func testAWaitReturnsWhenTheDatabaseBreaks() throws {
    openRunner()
    let gate = try CommandGate()
    try register("job", steps: [Self.shell("a", gate.wait)])
    let run = try start("job")
    var result: Result<RunDetail, Error>?
    try runner.wait(for: run, seconds: 3600) { _ in
      result = Result { try self.runner.detail(of: run) }
    }

    XCTAssertThrowsError(
      try runner.store.perform { _ in throw SQLiteError(code: SQLITE_CORRUPT, message: "broken") })

    XCTAssertThrowsError(try XCTUnwrap(result, "返らない").get()) {
      guard case .unavailable(let reason)? = $0 as? JobStoreError else { return XCTFail("\($0)") }
      XCTAssertTrue(reason.contains("broken"), reason)
    }
  }

  // MARK: - まとめ取り消し

  /// 取り消すのは、指定したジョブの、まだ始まっていない実行だけ。
  func testCancellingTheWaitingRunsLeavesStartedAndCalledOnes() throws {
    openRunner()
    let gate = try CommandGate()
    let port: JobFields = ["resources": ["port"]]
    let steps = [Self.shell("a", gate.wait)]
    try register("job", port.merging(["concurrency": ["kind": "queue"]]) { $1 }, steps: steps)
    try register("other", port, steps: steps)
    try register("caller", steps: [Self.subjob("s", "job")])
    let started = try start("job")
    let waiting = [try start("job"), try start("job")]
    let other = try start("other")
    let caller = try start("caller")
    let called = try XCTUnwrap(stored(caller).steps["s"]?.calledRun)
    XCTAssertEqual(try stored(called).status, .queued, "前提: 呼ばれた実行も、空きを待っている")

    XCTAssertEqual(try runner.cancelWaitingRuns(of: JobStoreTests.key("job")), waiting)

    for run in try waiting.map({ try stored($0) }) {
      XCTAssertEqual(run.status, .cancelled)
      XCTAssertNotNil(run.reason)
    }
    try gate.open()
    for run in [started, other, caller] { XCTAssertEqual(try ended(run).status, .succeeded) }
  }
}
