import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

final class OrbeReportWireTests: OrbeTestCase {
  private static let tabId = 7

  private var listenFD: Int32 = -1
  private var socketPath = ""

  override func setUpWithError() throws {
    socketPath = TestScratch.root.appendingPathComponent("r.sock").path
    XCTAssertLessThan(socketPath.utf8.count, 104, "listener の socket path が sun_path 上限を超える")

    unlink(socketPath)
    listenFD = socket(AF_UNIX, SOCK_STREAM, 0)
    XCTAssertGreaterThanOrEqual(listenFD, 0, "listener socket を作れない")
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let bytes = socketPath.utf8CString
    withUnsafeMutablePointer(to: &addr.sun_path) { raw in
      raw.withMemoryRebound(to: CChar.self, capacity: 104) { dst in
        bytes.withUnsafeBufferPointer { src in
          dst.update(from: src.baseAddress!, count: min(src.count, 104))
        }
      }
    }
    let length = socklen_t(MemoryLayout<sockaddr_un>.size)
    let bound = withUnsafePointer(to: &addr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(listenFD, $0, length) }
    }
    XCTAssertEqual(bound, 0, "listener を bind できない（errno=\(errno)）")
    XCTAssertEqual(listen(listenFD, 8), 0, "listener を listen できない（errno=\(errno)）")
    let flags = fcntl(listenFD, F_GETFL)
    XCTAssertTrue(flags >= 0 && fcntl(listenFD, F_SETFL, flags | O_NONBLOCK) >= 0, "O_NONBLOCK 失敗")
  }

  override func tearDownWithError() throws {
    if listenFD >= 0 { Darwin.close(listenFD) }
    listenFD = -1
    unlink(socketPath)
  }

  private struct Served {
    var line: String
    var closedAfterStart: TimeInterval
    var closedAfterReply: TimeInterval?
  }

  private final class OneShotServer {
    private let lock = NSLock()
    private var stopped = false
    private var served: Served?
    private let done = DispatchSemaphore(value: 0)
    private let started = Date()

    init(listenFD: Int32, reply: Bool) {
      DispatchQueue.global().async { [self] in
        defer { done.signal() }
        while true {
          let last = lock.withLock { stopped }
          var pfd = pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0)
          if poll(&pfd, 1, 50) > 0 { break }
          if last { return }
        }
        let fd = accept(listenFD, nil, nil)
        guard fd >= 0 else { return }
        defer { Darwin.close(fd) }
        let flags = fcntl(fd, F_GETFL)
        if flags >= 0 { _ = fcntl(fd, F_SETFL, flags & ~O_NONBLOCK) }
        var noSigPipe: Int32 = 1
        _ = setsockopt(
          fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        let line = Self.readLine(fd)
        var repliedAt: Date?
        if reply {
          let response = Data(#"{"jsonrpc":"2.0","id":1,"result":{}}"#.utf8 + [0x0A])
          _ = response.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
          repliedAt = Date()
        }
        _ = Self.readLine(fd)
        let closedAt = Date()
        let result = Served(
          line: String(data: line, encoding: .utf8) ?? "",
          closedAfterStart: closedAt.timeIntervalSince(started),
          closedAfterReply: repliedAt.map { closedAt.timeIntervalSince($0) })
        lock.withLock { served = result }
      }
    }

    func finish() -> Served? {
      lock.withLock { stopped = true }
      _ = done.wait(timeout: .now() + ControlProcess.processTimeout)
      return lock.withLock { served }
    }

    private static func readLine(_ fd: Int32) -> Data {
      var line = Data()
      var byte: UInt8 = 0
      while read(fd, &byte, 1) > 0, byte != 0x0A { line.append(byte) }
      return line
    }
  }

  private func run(
    agent: String = "claude", state: String, stdin: String, extraEnv: [String: String] = [:],
    dropping: [String] = [], reply: Bool = true, file: StaticString = #filePath, line: UInt = #line
  ) -> (served: Served?, elapsed: TimeInterval) {
    var env = [
      "PATH": "/usr/bin:/bin", "ORBE_TAB": String(Self.tabId), "ORBE_SOCK": socketPath,
    ]
    for (key, value) in extraEnv { env[key] = value }
    for key in dropping { env.removeValue(forKey: key) }
    let server = OneShotServer(listenFD: listenFD, reply: reply)
    let started = Date()
    let outcome = ControlProcess.run(
      ControlProcess.executable("orbe-report"), [agent, state], env: env, stdin: stdin,
      file: file, line: line)
    let elapsed = Date().timeIntervalSince(started)
    XCTAssertEqual(
      outcome.status, 0, "orbe-report は常に exit 0: \(outcome.stderr)", file: file, line: line)
    return (server.finish(), elapsed)
  }

  private func report(
    agent: String = "claude", state: String, stdin: String, extraEnv: [String: String] = [:],
    dropping: [String] = [], file: StaticString = #filePath, line: UInt = #line
  ) -> String? {
    run(
      agent: agent, state: state, stdin: stdin, extraEnv: extraEnv, dropping: dropping,
      file: file, line: line
    )
    .served?.line
  }

  private func request(
    _ raw: String?, file: StaticString = #filePath, line: UInt = #line
  ) throws -> (method: String, params: [String: Any]) {
    let text = try XCTUnwrap(raw, "orbe-report が listener へ 1 行も書かない", file: file, line: line)
    let data = try XCTUnwrap(text.data(using: .utf8), file: file, line: line)
    let obj = try XCTUnwrap(
      try JSONSerialization.jsonObject(with: data) as? [String: Any],
      "書かれた行が JSON オブジェクトでない: \(text)", file: file, line: line)
    return (
      try XCTUnwrap(obj["method"] as? String, "method が無い: \(text)", file: file, line: line),
      try XCTUnwrap(obj["params"] as? [String: Any], "params が無い: \(text)", file: file, line: line)
    )
  }

  private var reportAgentKeys: Set<String> {
    Set(ControlServer.verbs["report_agent"]?.params.keys.map { $0 } ?? [])
  }

  func testReportAgentWireCarriesFullParameterSet() throws {
    let raw = report(
      state: "waiting",
      stdin: #"{"session_id":"s-1","message":"許可しますか"}"#)
    let (method, params) = try request(raw)

    XCTAssertEqual(method, "report_agent", "hook の状態報告が乗る control メソッド名")
    XCTAssertEqual(
      Set(params.keys), ["tabId", "agent", "state", "sessionId", "message", "messageSource"],
      "params のキー集合（増減はどちらも受け側との断絶になる）")
    XCTAssertTrue(Set(params.keys).isSubset(of: reportAgentKeys), "受け側が知らない鍵として断らない")
    XCTAssertEqual(params["tabId"] as? Int, Self.tabId, "報告元は ORBE_TAB の値をそのまま載せる")
    XCTAssertEqual(params["agent"] as? String, "claude", "argv[1] が agent")
    XCTAssertEqual(params["state"] as? String, "waiting", "argv[2] が state")
    XCTAssertEqual(params["sessionId"] as? String, "s-1", "stdin の session_id が sessionId になる")
    XCTAssertEqual(params["message"] as? String, "許可しますか")
    XCTAssertEqual(
      params["messageSource"] as? String, "notification", "抽出した出所の語をそのまま載せる")
  }

  func testSessionEndReasonRidesOnTheWireOnlyWhenPresent() throws {
    let ended = try request(
      report(state: "clear", stdin: #"{"session_id":"s-1","reason":"logout"}"#))
    XCTAssertEqual(ended.params["reason"] as? String, "logout", "stdin の reason が reason になる")
    XCTAssertTrue(
      Set(ended.params.keys).isSubset(of: reportAgentKeys), "条件付きで載る reason も受け側が断らない")

    let plain = try request(report(state: "clear", stdin: #"{"session_id":"s-1"}"#))
    XCTAssertNil(plain.params["reason"], "reason を持たない hook では載せない")
  }

  func testRunningBackgroundTasksRewriteDoneToWorkingOnTheWire() throws {
    let raw = report(
      state: "done",
      stdin: #"{"background_tasks":[{"status":"running"}],"last_assistant_message":"完了"}"#)
    let (_, params) = try request(raw)

    XCTAssertEqual(params["state"] as? String, "working", "走っている裏タスクがあれば done は working")
    XCTAssertNil(params["message"], "working は文言を持たない（done 用の文言は載せない）")
  }

  func testSubagentPayloadNeverConnects() throws {
    let raw = report(state: "done", stdin: #"{"session_id":"s-1","agent_id":"sub-1"}"#)
    XCTAssertNil(raw, "agent_id 入りの報告は socket へ接続しない")
  }

  func testMissingTabOrSocketEnvNeverConnects() throws {
    XCTAssertNil(
      report(state: "working", stdin: "{}", dropping: ["ORBE_TAB"]),
      "ORBE_TAB が無ければ報告しない")
    XCTAssertNil(
      report(state: "working", stdin: "{}", dropping: ["ORBE_SOCK"]),
      "ORBE_SOCK が無ければ報告しない")
  }

  func testReporterClosesTheConnectionAsSoonAsTheReplyArrives() throws {
    let served = try XCTUnwrap(
      run(state: "idle", stdin: #"{"session_id":"s-1"}"#).served, "orbe-report が接続しない")
    XCTAssertLessThan(
      try XCTUnwrap(served.closedAfterReply), 1, "応答を受けた後も、上限まで接続を保っている")
  }

  func testReporterHoldsTheConnectionForAnUnresponsiveOrbeUntilTheLimitAndNoLonger() throws {
    let result = run(state: "idle", stdin: "{}", reply: false)
    let served = try XCTUnwrap(result.served, "orbe-report が接続しない")
    XCTAssertGreaterThanOrEqual(
      served.closedAfterStart, 1, "応答を待たずに、報告者が接続を閉じている")
    XCTAssertLessThan(result.elapsed, 5, "応答しない Orbe を上限を超えて待っている")
  }

  func testReporterDropsUnsafeSessionIdWhileDeliveringStateAndMessage() throws {
    let fromStdin = try request(
      report(
        state: "waiting",
        stdin: #"{"session_id":"--dangerously-skip-permissions","message":"許可しますか"}"#,
        extraEnv: ["ANTIGRAVITY_CONVERSATION_ID": "env-fallback"]))
    XCTAssertEqual(fromStdin.params["state"] as? String, "waiting")
    XCTAssertEqual(fromStdin.params["message"] as? String, "許可しますか")
    XCTAssertNil(
      fromStdin.params["sessionId"],
      "不正な session_id は破棄し、下位の環境変数へフォールバックせず状態報告を送る")

    let fromEnv = try request(
      report(
        agent: "agy", state: "working", stdin: "{}",
        extraEnv: ["ANTIGRAVITY_CONVERSATION_ID": "-bad"]))
    XCTAssertEqual(fromEnv.params["state"] as? String, "working")
    XCTAssertNil(fromEnv.params["sessionId"], "環境変数の不正会話 ID も載せない")

    let validEnv = try request(
      report(
        agent: "agy", state: "working", stdin: "{}",
        extraEnv: ["ANTIGRAVITY_CONVERSATION_ID": "agy-conv-1"]))
    XCTAssertEqual(validEnv.params["sessionId"] as? String, "agy-conv-1")
  }
}
