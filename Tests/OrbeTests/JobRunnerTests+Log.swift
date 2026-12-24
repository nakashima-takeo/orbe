import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ステップのログ。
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

  /// AI の最終発言も、コマンドの出力と同じ所から読める。途中の発言は、最終発言が無くても、代わりに出さない。
  func testTheFinalMessageOfAnAgentIsReadableAsItsOutput() throws {
    try HarnessEngineTestSupport.stageBundledOrbeMcp()
    openRunner()
    try register(
      "job",
      steps: [
        Self.agent("a", "!say 途中\n!ran build\n!say {\"x\":1}"),
        Self.agent(
          "b", "!say 途中\n!ran build\n!stop refusal", ["dependsOn": ["a"], "continueFrom": "a"]),
      ])

    let run = try ended(start("job")).id

    let attempts = try readLog(run).attempts
    XCTAssertEqual(attempts.map(\.succeeded), [true, false])
    XCTAssertEqual(attempts.map(\.output?.text), [#"{"x":1}"#, nil])
    XCTAssertEqual(attempts.map(\.json), [.object(["x": .number(1)]), nil])
    let steps = try runner.detail(of: run).content.get().steps
    XCTAssertEqual(steps["b"]?.reason, attempts[1].reason)
    XCTAssertNotNil(steps["a"]?.state.result?.conversation)
    XCTAssertEqual(
      steps["b"]?.state.result?.conversation, steps["a"]?.state.result?.conversation)
  }
}
