import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 動いているステップのログ。
extension JobRunnerTests {
  private func readLog(_ run: UUID) throws -> RunLog {
    var log: RunLog?
    try runner.readLog(of: run, RunLogRange(step: nil, attempt: nil, tailBytes: 100)) { log = $0 }
    pumpMain(until: { log != nil }, "ログが返らない")
    return try XCTUnwrap(log)
  }

  /// 読めないと、止まって見えるコマンドが何を待っているかが、上限の時間で打ち切られるまで分からない。文字の途中までが届いているときは、
  /// その文字が届き終わるまで含めない。
  func testTheOutputSoFarOfARunningStepIsReadable() throws {
    openRunner()
    let gate = try CommandGate()
    try register(
      "job",
      steps: [
        Self.shell(
          "a",
          #"printf 'asking\343\201'; printf 'warned\343' >&2; "# + gate.wait
            + #"; printf '\202\n'; printf '\201\202\n' >&2"#)
      ])
    let run = try start("job")

    var attempt: LoggedAttempt?
    pumpMain(
      until: {
        attempt = try? readLog(run).attempts.first
        return attempt?.output?.text == "asking" && attempt?.errorOutput?.text == "warned"
      }, "今までの出力が読めない")
    XCTAssertNil(attempt?.succeeded, "まだ終わっていない")

    try gate.open()
    _ = try ended(run)
    let log = try readLog(run)
    XCTAssertEqual(log.attempts.map(\.output?.text), ["askingあ"])
    XCTAssertEqual(log.attempts.map(\.errorOutput?.text), ["warnedあ"])
  }
}
