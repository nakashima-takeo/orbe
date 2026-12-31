import Darwin
import Foundation
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

final class OrbeReportWireTests: OrbeTestCase {
  private static let tabId = 7

  private var listener: Int32 = -1

  override func setUpWithError() throws {
    listener = try UnixSocket.listen(
      at: TestScratch.caseDir.appendingPathComponent("report.sock").path)
  }

  override func tearDownWithError() throws {
    if listener >= 0 { Darwin.close(listener) }
    listener = -1
  }

  private final class OneShotReceiver {
    private let lock = NSLock()
    private var stopped = false
    private var received: Data?
    private let finishing = DispatchSemaphore(value: 0)
    private let done = DispatchSemaphore(value: 0)

    init(listener: Int32, closes: Bool) {
      DispatchQueue.global().async { [self] in
        defer { done.signal() }
        while true {
          let last = lock.withLock { stopped }
          var pfd = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
          if poll(&pfd, 1, 50) > 0 { break }
          if last { return }
        }
        guard let descriptor = try? UnixSocket.accept(from: listener) else { return }
        let connection = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        let bytes = try? connection.readToEnd()
        lock.withLock { received = bytes }
        if !closes { finishing.wait() }
        try? connection.close()
      }
    }

    func finish() -> Data? {
      lock.withLock { stopped = true }
      finishing.signal()
      _ = done.wait(timeout: .now() + ControlProcess.processTimeout)
      return lock.withLock { received }
    }
  }

  private func run(
    agent: String = "claude", state: String, stdin: String, extraEnv: [String: String] = [:],
    dropping: [String] = [], closes: Bool = true, file: StaticString = #filePath,
    line: UInt = #line
  ) -> (report: Data?, elapsed: TimeInterval) {
    var env = [
      "PATH": "/usr/bin:/bin", "ORBE_TAB": String(Self.tabId),
      "ORBE_SOCK": TestScratch.caseDir.appendingPathComponent("control.sock").path,
      "ORBE_SHELL_ID": "shell-1",
    ]
    for (key, value) in extraEnv { env[key] = value }
    for key in dropping { env.removeValue(forKey: key) }
    let receiver = OneShotReceiver(listener: listener, closes: closes)
    let started = Date()
    let outcome = ControlProcess.run(
      ControlProcess.executable("orbe-report"), [agent, state], env: env, stdin: stdin,
      file: file, line: line)
    let elapsed = Date().timeIntervalSince(started)
    XCTAssertEqual(
      outcome.status, 0, "orbe-report は常に exit 0: \(outcome.stderr)", file: file, line: line)
    return (receiver.finish(), elapsed)
  }

  private func report(
    agent: String = "claude", state: String, stdin: String, extraEnv: [String: String] = [:],
    dropping: [String] = [], file: StaticString = #filePath, line: UInt = #line
  ) throws -> [String: Any] {
    let bytes = try XCTUnwrap(
      run(
        agent: agent, state: state, stdin: stdin, extraEnv: extraEnv, dropping: dropping,
        file: file, line: line
      ).report, "orbe-report が受け口へ何も書かない", file: file, line: line)
    return try XCTUnwrap(
      try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
      "書かれたものが JSON オブジェクトでない", file: file, line: line)
  }

  func testReportCarriesTheFullSetOfItems() throws {
    let before = Date().timeIntervalSince1970
    let report = try report(
      state: "waiting",
      stdin: #"{"session_id":"s-1","message":"許可しますか","tool_name":"AskUserQuestion"}"#)

    XCTAssertEqual(
      Set(report.keys),
      [
        "terminal", "shellId", "agent", "state", "sessionId", "message", "messageSource",
        "reportedAt", "toolName",
      ], "項目の名前は、版の違う端末ホストと Orbe が読む")
    XCTAssertEqual(report["terminal"] as? Int, Self.tabId, "宛先は ORBE_TAB の値")
    XCTAssertEqual(report["shellId"] as? String, "shell-1", "ORBE_SHELL_ID の値")
    XCTAssertEqual(report["agent"] as? String, "claude", "argv[1] が agent")
    XCTAssertEqual(report["state"] as? String, "waiting", "argv[2] が state")
    XCTAssertEqual(report["sessionId"] as? String, "s-1", "stdin の session_id が sessionId になる")
    XCTAssertEqual(report["message"] as? String, "許可しますか")
    XCTAssertEqual(
      report["messageSource"] as? String, "notification", "抽出した出所の語をそのまま載せる")
    XCTAssertEqual(report["toolName"] as? String, "AskUserQuestion", "stdin の tool_name")
    let reportedAt = try XCTUnwrap(report["reportedAt"] as? Double)
    XCTAssertTrue(
      (before...Date().timeIntervalSince1970).contains(reportedAt), "1970 年からの秒: \(reportedAt)")
  }

  func testReportOutsideAShellThatHasAnIdentifierOmitsIt() throws {
    let report = try report(state: "clear", stdin: "{}", dropping: ["ORBE_SHELL_ID"])
    XCTAssertNil(report["shellId"], "識別子が無くても報告する")
  }

  func testSessionEndReasonIsReportedOnlyWhenPresent() throws {
    let ended = try report(state: "clear", stdin: #"{"session_id":"s-1","reason":"logout"}"#)
    XCTAssertEqual(ended["reason"] as? String, "logout", "stdin の reason が reason になる")

    let plain = try report(state: "clear", stdin: #"{"session_id":"s-1"}"#)
    XCTAssertNil(plain["reason"], "reason を持たない hook では載せない")
  }

  func testRunningBackgroundTasksRewriteDoneToWorking() throws {
    let report = try report(
      state: "done",
      stdin: #"{"background_tasks":[{"status":"running"}],"last_assistant_message":"完了"}"#)

    XCTAssertEqual(report["state"] as? String, "working", "走っている裏タスクがあれば done は working")
    XCTAssertNil(report["message"], "working は文言を持たない（done 用の文言は載せない）")
    XCTAssertEqual(
      report["completion"] as? [String: String], ["message": "完了"], "応答の終わりと応答文は、状態とは別に載せる")
    XCTAssertEqual(
      (report["response"] as? [String: Any])?["text"] as? String, "完了",
      "応答の全文は、読み替える前の状態で決めて載せる")
  }

  func testASubagentReportsOnlyTheEndOfItsTools() throws {
    let before = Date().timeIntervalSince1970
    let report = try report(
      state: "working",
      stdin: #"{"session_id":"s-1","agent_id":"sub-1","hook_event_name":"PostToolBatch"}"#)
    XCTAssertEqual(Set(report.keys), ["terminal", "shellId", "toolEnd"])
    let end = try XCTUnwrap(report["toolEnd"] as? [String: Any])
    XCTAssertEqual(Set(end.keys), ["subagentId", "endedAt"])
    XCTAssertEqual(end["subagentId"] as? String, "sub-1")
    let endedAt = try XCTUnwrap(end["endedAt"] as? Double)
    XCTAssertTrue((before...Date().timeIntervalSince1970).contains(endedAt), "\(endedAt)")

    for (state, event) in [("done", "SubagentStop"), ("working", "UserPromptSubmit")] {
      let input = #"{"session_id":"s-1","agent_id":"sub-1","hook_event_name":"\#(event)"}"#
      XCTAssertNil(run(state: state, stdin: input).report, event)
    }
    let unsafe = #"{"agent_id":"--resume","hook_event_name":"PostToolBatch"}"#
    XCTAssertNil(run(state: "working", stdin: unsafe).report)
  }

  func testMissingTabOrSocketEnvNeverConnects() {
    for name in ["ORBE_TAB", "ORBE_SOCK"] {
      XCTAssertNil(
        run(state: "working", stdin: "{}", dropping: [name]).report, "\(name) が無ければ報告しない")
    }
  }

  func testReporterWaitsForAnUnresponsiveHostUntilTheLimitAndNoLonger() {
    let result = run(state: "idle", stdin: "{}", closes: false)
    XCTAssertNotNil(result.report, "待つのをやめても、送り終えた報告は届く")
    XCTAssertGreaterThanOrEqual(result.elapsed, 0.5, "受け取られるのを待たずに終わっている")
    XCTAssertLessThan(result.elapsed, 5, "応答しない端末ホストを上限を超えて待っている")
  }

  func testReporterDropsUnsafeSessionIdWhileDeliveringStateAndMessage() throws {
    let fromStdin = try report(
      state: "waiting",
      stdin: #"{"session_id":"--dangerously-skip-permissions","message":"許可しますか"}"#,
      extraEnv: ["ANTIGRAVITY_CONVERSATION_ID": "env-fallback"])
    XCTAssertEqual(fromStdin["state"] as? String, "waiting")
    XCTAssertEqual(fromStdin["message"] as? String, "許可しますか")
    XCTAssertNil(
      fromStdin["sessionId"], "不正な session_id は破棄し、下位の環境変数へフォールバックせず状態報告を送る")

    let validEnv = try report(
      agent: "agy", state: "working", stdin: "{}",
      extraEnv: ["ANTIGRAVITY_CONVERSATION_ID": "agy-conv-1"])
    XCTAssertEqual(validEnv["sessionId"] as? String, "agy-conv-1")
  }
}
