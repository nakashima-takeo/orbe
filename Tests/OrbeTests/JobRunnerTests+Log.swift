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

  /// 読めないと、止まって見えるコマンドが何を待っているかが、上限の時間で打ち切られるまで分からない。
  func testTheOutputSoFarOfARunningStepIsReadable() throws {
    openRunner()
    let gate = try CommandGate()
    try register(
      "job", steps: [Self.shell("a", "echo asking; echo warned >&2; \(gate.wait); echo done")])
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
    XCTAssertEqual(try readLog(run).attempts.map(\.output?.text), ["asking\ndone"])
  }
}
