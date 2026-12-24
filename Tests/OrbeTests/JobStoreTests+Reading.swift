import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 実行の一覧とログの参照。
///
/// 壊れると何が起きるか: 一覧をたどっても、失敗した実行が出てこない。登録し直したジョブの一覧に、前のジョブの失敗が混ざる。途中から始まる
/// 出力を、全体だと思って読む。
extension JobStoreTests {
  /// ページごとの、実行の ID。
  private func pages(of store: JobStore, limit: Int) throws -> [[UUID]] {
    var pages: [[UUID]] = []
    var before: Int?
    // 続きがあると返し続けても、止まるようにする。
    while pages.count < 10 {
      let page = try store.history(in: .all, before: before, limit: limit)
      pages.append(page.runs.map(\.id))
      guard let next = page.next else { break }
      before = next
    }
    return pages
  }

  /// 進め直した実行は、受け付けからやり直すので、先頭に戻る。
  func testPagesOfTheHistoryShowEveryRunOnceFromTheNewest() throws {
    let store = openStore()
    let job = try Self.define("job")
    try register(job, in: store)
    var runner = StoredJobRunner(store, now: Self.base)
    let runs = try (0..<4).map { _ in
      let run = try runner.start(job)
      try runner.finish(run, "a", StepAttemptEnd(succeeded: false))
      return run
    }
    try runner.operate(runs[1]) { try $0.rerun() }

    XCTAssertEqual(
      try pages(of: store, limit: 2), [[runs[1], runs[3]], [runs[2], runs[0]]],
      "最後のページがちょうど埋まっても、空のページは続かない")
    XCTAssertEqual(try pages(of: store, limit: 3), [[runs[1], runs[3], runs[2]], [runs[0]]])
  }

  /// 削除する前に動き出した実行は、同じ ID で登録し直したジョブの一覧に出ない。ほかのジョブから呼ばれた実行は、どの一覧にも出ず、呼んだ
  /// 実行の詳細からたどれる。
  func testTheHistoryOfAJobHasOnlyRunsStartedOnTheirOwnSinceItWasRegistered() throws {
    let store = openStore()
    let job = try Self.define("job", ["concurrency": ["kind": "queue"]])
    let caller = try Self.define("caller", steps: [["id": "call", "kind": "subjob", "job": "job"]])
    for job in [job, caller] { try register(job, in: store) }
    var runner = StoredJobRunner(store, now: Self.base)
    _ = try runner.start(job)
    XCTAssertTrue(try store.deleteJob(Self.key("job"), now: Self.base))
    try register(job, in: store)
    let own = try runner.start(job)
    let parent = try runner.start(caller)
    let call = StepAddress(run: parent, step: "call")
    let called = try runner.start(job, calledBy: call)
    func listed(_ scope: JobScope) throws -> [UUID] {
      try store.history(in: scope, before: nil, limit: 10).runs.map(\.id)
    }

    XCTAssertEqual(try listed(.job(Self.key("job"))), [own])
    for scope in [JobScope.all, .workspace(Self.workspace)] {
      let runs = try listed(scope)
      XCTAssertTrue(runs.contains(parent), "\(scope)")
      XCTAssertFalse(runs.contains(called), "\(scope)")
    }
    XCTAssertEqual(try listed(.workspace(UUID())), [], "ほかの workspace の実行")
    XCTAssertEqual(try store.detail(of: parent).content.get().steps["call"]?.calledRun, called)
    XCTAssertEqual(try store.detail(of: called).caller, call)
  }

  /// 文字の途中では切らない。先頭が欠けていれば、保存するときに捨てたのか、参照で省いたのかによらず、そのことが分かる。
  func testALogShowsTheEndOfEachOutputAndWhetherItIsWhole() throws {
    let store = openStore()
    let job = try Self.define("job")
    try register(job, in: store)
    var runner = StoredJobRunner(store, now: Self.base)
    let run = try runner.start(job)
    let json = JSONValue.string("0123456789")
    try runner.finish(
      run, "a",
      StepAttemptEnd(
        succeeded: true, output: StepOutput("あいう"), errorOutput: StepOutput("x", isTruncated: true),
        json: json))
    func attempt(tailBytes: Int) throws -> LoggedAttempt {
      let range = RunLogRange(step: nil, attempt: nil, tailBytes: tailBytes)
      return try XCTUnwrap(store.log(of: run, range).attempts.first)
    }

    let short = try attempt(tailBytes: "あいう".utf8.count - 1)
    XCTAssertEqual(short.output?.text, "いう")
    XCTAssertEqual(short.output?.isTruncated, true)
    XCTAssertEqual(short.output?.savedBytes, "あいう".utf8.count)
    XCTAssertNil(short.json, "途中までの JSON は、値として読めない")
    XCTAssertEqual(short.jsonBytes, #""0123456789""#.utf8.count)

    let whole = try attempt(tailBytes: 100)
    XCTAssertEqual(whole.output?.text, "あいう")
    XCTAssertEqual(whole.output?.isTruncated, false)
    XCTAssertEqual(whole.errorOutput?.text, "x")
    XCTAssertEqual(whole.errorOutput?.isTruncated, true)
    XCTAssertEqual(whole.json, json)
  }

  /// 空の出力と、強制終了などで残らなかった出力を区別できる。
  func testAnEmptyOutputIsNotReportedAsMissing() throws {
    let store = openStore()
    let job = try Self.define("job")
    try register(job, in: store)
    var runner = StoredJobRunner(store, now: Self.base)
    let run = try runner.start(job)
    try runner.finish(
      run, "a", StepAttemptEnd(succeeded: true, output: StepOutput("", isTruncated: true)))

    let range = RunLogRange(step: nil, attempt: nil, tailBytes: 100)
    let attempt = try XCTUnwrap(store.log(of: run, range).attempts.first)

    XCTAssertEqual(attempt.output?.text, "")
    XCTAssertEqual(attempt.output?.isTruncated, true)
    XCTAssertEqual(attempt.output?.savedBytes, 0)
    XCTAssertNil(attempt.errorOutput)
  }

  /// 番号の打ち間違いと、残す範囲を過ぎて消えた記録を、出力の無い記録と区別できる。
  func testAskingForAnAttemptThatIsNotKeptIsRefusedWithTheReason() throws {
    let store = openStore()
    let job = try Self.define(
      "job", steps: [Self.command("a"), Self.command("b", ["dependsOn": ["a"]])])
    try register(job, in: store)
    var runner = StoredJobRunner(store, now: Self.base)
    let run = try runner.start(job)
    for attempt in 1...12 {
      if attempt > 1 { try runner.operate(run) { try $0.rerun() } }
      try runner.finish(run, "a", StepAttemptEnd(succeeded: false))
    }
    func log(_ step: String, _ attempt: Int?) throws -> [Int] {
      try store.log(of: run, RunLogRange(step: step, attempt: attempt, tailBytes: 1)).attempts
        .map(\.number)
    }

    for kept in [3, 12] { XCTAssertEqual(try log("a", kept), [kept]) }
    for (step, attempt, reason) in [
      ("a", 2, "attempt 2 of step \"a\" is no longer kept"),
      ("a", 13, "unknown attempt 13 of step \"a\""), ("a", 0, "unknown attempt 0 of step \"a\""),
      ("b", 1, "unknown attempt 1 of step \"b\""), ("c", 1, "unknown step \"c\""),
    ] {
      XCTAssertThrowsError(try log(step, attempt), reason) {
        XCTAssertEqual($0 as? JobStoreError, .failed(reason))
      }
    }
    XCTAssertEqual(try log("b", nil), [], "まだ動いていないステップには、記録が無い")
  }
}
