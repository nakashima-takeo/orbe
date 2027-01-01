import Darwin
import Foundation
import OrbePaths
import OrbeRemoteWire
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

private final class RequestProcess {
  private let process = Process()
  private let input = Pipe()
  private let output = Pipe()
  private var stdout: String?

  init(_ executable: URL, _ arguments: [String], env: [String: String], stdin: Data) throws {
    process.executableURL = executable
    process.arguments = arguments
    process.environment = env
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    // 起動した後に書くと、読まずに終わったときに SIGPIPE でテストが終わる。
    try input.fileHandleForWriting.write(contentsOf: stdin)
    try process.run()
    try input.fileHandleForWriting.close()
    let reading = output.fileHandleForReading
    DispatchQueue.global().async { [weak self] in
      let text = String(bytes: reading.readDataToEndOfFile(), encoding: .utf8)
      DispatchQueue.main.async { self?.stdout = text }
    }
  }

  var isRunning: Bool { process.isRunning }

  func finish(file: StaticString = #filePath, line: UInt = #line) -> String? {
    pumpMain(
      until: { !process.isRunning && stdout != nil }, timeout: ControlProcess.processTimeout,
      "orbe-request が終わらない", file: file, line: line)
    guard !process.isRunning else { return nil }
    XCTAssertEqual(process.terminationStatus, 0, file: file, line: line)
    return stdout
  }

  func kill() {
    if process.isRunning { Darwin.kill(process.processIdentifier, SIGKILL) }
  }
}

private final class ReportSocket {
  private let source: any DispatchSourceRead

  init(at path: String, onReport: @escaping (Data) -> Void) throws {
    let listener = try UnixSocket.listen(at: path)
    source = DispatchSource.makeReadSource(fileDescriptor: listener, queue: .global())
    source.setEventHandler {
      guard let descriptor = try? UnixSocket.accept(from: listener) else { return }
      let connection = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
      guard let report = try? connection.readToEnd() else { return }
      DispatchQueue.main.async { onReport(report) }
    }
    source.setCancelHandler { Darwin.close(listener) }
    source.resume()
  }

  func close() { source.cancel() }
}

extension ClaudeRequestDeliveryTests {
  private static let program = ControlProcess.executable("orbe-request")

  private func environment(_ extra: [String: String] = [:]) -> [String: String] {
    ControlProcess.childEnv(
      [
        OrbePaths.sockEnvVar: ControlProcess.otherSocketPath, "ORBE_TAB": "1",
        "CLAUDE_CODE_ENTRYPOINT": "cli",
      ].merging(extra) { $1 })
  }

  private func serve() {
    ControlServer.shared.start(target: session, screen: nil)
    ControlServer.shared.queue.sync {}
  }

  private func receiveReports(_ onReport: @escaping (Data) -> Void) throws {
    let paths = TerminalHostPaths(controlSocket: ControlProcess.otherSocketPath)
    let socket = try ReportSocket(at: paths.reportSocket, onReport: onReport)
    addTeardownBlock { socket.close() }
  }

  private func passReportsToTheTerminal() throws {
    let terminal = try terminal()
    try receiveReports { terminal.applyReports([.hook($0)]) }
  }

  private func hookInput(
    _ toolName: String, _ toolInput: [String: Any], _ extra: [String: Any] = [:]
  ) throws -> Data {
    let input: [String: Any] = [
      "hook_event_name": "PermissionRequest", "session_id": "s-1", "cwd": "/tmp",
      "tool_name": toolName, "tool_input": toolInput,
    ]
    return try JSONSerialization.data(withJSONObject: input.merging(extra) { $1 })
  }

  private func waitForTheRequest(
    file: StaticString = #filePath, line: UInt = #line
  ) throws -> OpenRequest {
    pumpMain(
      until: { session.openRequests.contains(where: \.isAnswerable) },
      timeout: ControlProcess.processTimeout, "答えられるようにならない", file: file, line: line)
    return try XCTUnwrap(
      session.openRequests.first(where: \.isAnswerable), file: file, line: line)
  }

  func testTheHookWaitsForTheAnswerOfADeviceAndWritesItForClaude() throws {
    let file = TestScratch.caseDir.appendingPathComponent("a.txt")
    try Data("a\nold\n".utf8).write(to: file)
    serve()
    try passReportsToTheTerminal()
    try notice(.blocked, "approve Write: \(file.path)")
    let hook = try RequestProcess(
      Self.program, ["claude"], env: environment(),
      stdin: hookInput("Write", ["file_path": file.path, "content": "a\nnew\n"]))
    addTeardownBlock { hook.kill() }

    let request = try waitForTheRequest()
    XCTAssertEqual(request.row.heading, file.path)
    let content: RemoteRequestContent = try phone.reply(
      to: "get_request", ["requestId": request.id])
    XCTAssertEqual(
      content.materials?.first?.rows?.map(\.text), ["a", "old", "new"], "今の中身は、フックが読んで渡す")
    XCTAssertTrue(hook.isRunning)
    XCTAssertEqual(try choose("reject", for: request.id), .accepted)
    let output = try ClaudeRequestTests.object(hook.finish())
    let decision = (output["hookSpecificOutput"] as? [String: Any])?["decision"] as? [String: Any]
    XCTAssertEqual(decision?["behavior"] as? String, "deny")
  }

  func testTheHookConnectsAgainWithTheSameRequestWhenOrbeReturns() throws {
    serve()
    try passReportsToTheTerminal()
    try notice(.blocked, "approve Bash: ls")
    let hook = try RequestProcess(
      Self.program, ["claude"], env: environment(), stdin: hookInput("Bash", ["command": "ls"]))
    addTeardownBlock { hook.kill() }
    let id = try waitForTheRequest().id

    ControlServer.shared.stop()
    pumpMain(until: { session.requestHooks.isEmpty }, "つながっているフックが残る")
    nextTurn()
    XCTAssertEqual(session.openRequests.map(\.isAnswerable), [false])
    serve()
    XCTAssertEqual(try waitForTheRequest().id, id)

    try notice(.working)
    XCTAssertEqual(hook.finish(), "", "Mac で答えると、何も書かずに終わる")
  }

  func testTheHookOfASubagentEndsWithoutADecisionWhenOrbeLeaves() throws {
    serve()
    try passReportsToTheTerminal()
    try notice(.working)
    let hook = try RequestProcess(
      Self.program, ["claude"], env: environment(),
      stdin: hookInput("Bash", ["command": "ls"], ["agent_id": "a-1"]))
    addTeardownBlock { hook.kill() }
    _ = try waitForTheRequest()

    ControlServer.shared.stop()
    XCTAssertEqual(hook.finish(), "", "切れた後も待つと、Mac でも答えられない")
  }

  func testTheHookEndsWithClaude() throws {
    serve()
    try passReportsToTheTerminal()
    try notice(.blocked, "approve Bash: ls")
    let folder = TestScratch.caseDir
    let input = folder.appendingPathComponent("input.json")
    try hookInput("Bash", ["command": "ls"]).write(to: input)
    let pidFile = folder.appendingPathComponent("pid")
    let claude = try RequestProcess(
      URL(fileURLWithPath: "/bin/sh"),
      [
        "-c", #""$1" claude < "$2" & echo $! > "$3"; wait"#, "sh", Self.program.path, input.path,
        pidFile.path,
      ], env: environment(), stdin: Data())
    addTeardownBlock { claude.kill() }
    _ = try waitForTheRequest()
    let text = try String(contentsOf: pidFile, encoding: .utf8)
    let pid = try XCTUnwrap(pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)))
    XCTAssertEqual(Darwin.kill(pid, 0), 0)

    claude.kill()

    pumpMain(until: { Darwin.kill(pid, 0) != 0 && errno == ESRCH }, "フックのプロセスが残る")
    pumpMain(until: { session.openRequests.isEmpty }, "終わった claude の確認が残る")
  }

  func testTheHookOfAClaudeThatHasAlreadyEndedRaisesNothing() throws {
    serve()
    var reported = 0
    try receiveReports { _ in reported += 1 }
    let input = TestScratch.caseDir.appendingPathComponent("input.json")
    try hookInput("Bash", ["command": "ls"]).write(to: input)
    let claude = try RequestProcess(
      URL(fileURLWithPath: "/bin/sh"),
      [
        "-c",
        #"(while kill -0 $$; do sleep 0.1; done; exec "$1" claude < "$2") 2> /dev/null &"#,
        "sh", Self.program.path, input.path,
      ], env: environment(), stdin: Data())
    addTeardownBlock { claude.kill() }
    XCTAssertEqual(claude.finish(), "")
    nextTurn()
    XCTAssertEqual(reported, 0)
  }

  func testTheHookLeavesTheRequestToTheMacUnlessItIsSureToWait() throws {
    let input = try hookInput("Bash", ["command": "ls"])
    func output(
      _ stdin: Data, _ extra: [String: String] = [:], dropping name: String? = nil
    ) throws -> String {
      let env = environment(extra).filter { $0.key != name }
      let outcome = ControlProcess.run(
        Self.program, ["claude"], env: env,
        stdin: try XCTUnwrap(String(bytes: stdin, encoding: .utf8)))
      XCTAssertEqual(outcome.status, 0)
      return outcome.stdout
    }
    XCTAssertEqual(try output(input), "", "端末ホストにつながらない")

    serve()
    var reported = 0
    try receiveReports { _ in reported += 1 }
    for name in ["ORBE_TAB", "ORBE_SOCK", "CLAUDE_CODE_ENTRYPOINT"] {
      XCTAssertEqual(try output(input, dropping: name), "", name)
    }
    XCTAssertEqual(try output(input, ["CLAUDE_CODE_ENTRYPOINT": "sdk-cli"]), "", "対話でない起動")
    let ofSubagent = try hookInput("Bash", ["command": "ls"], ["agent_id": "a-1"])
    for env in [["TMUX": "/tmp/tmux-501/default,1,0"], ["CLAUDE_CODE_SESSION_ATTENDED": "0"]] {
      XCTAssertEqual(try output(ofSubagent, env), "", "見られたときに出せないサブエージェントの確認: \(env)")
    }
    XCTAssertEqual(try output(Data("[".utf8)), "", "読めない入力")
    nextTurn()
    XCTAssertEqual(reported, 0, "待たない確認は、始まりも知らせない")

    mac.access.setEnabled(false)
    XCTAssertEqual(try output(input), "", "受け付けがオフ")
    pumpMain(until: { reported == 1 }, "始まりの報告が届かない")
  }

  private struct Asked {
    let toolName: String
    let toolInput: [String: Any]
    var env: [String: String] = [:]
    let subject: String
    var background: AgentRequestReport.Background?
    var isInTmux = false
    var subagentId: String?
  }

  func testTheReportTellsWhatIsAskedAndWhereTheConversationRuns() throws {
    let cases = [
      Asked(toolName: "Bash", toolInput: ["command": "ls\n-l"], subject: "ls\n-l"),
      Asked(
        toolName: "AskUserQuestion",
        toolInput: ["questions": [["question": "色は？"], ["question": "理由は？"]]],
        env: ["CLAUDE_CODE_SESSION_ATTENDED": "0"], subject: "色は？",
        background: AgentRequestReport.Background(cwd: "/tmp")),
      Asked(
        toolName: "ExitPlanMode", toolInput: ["plan": "\n \n# 計画\n\n1. 直す"],
        env: ["TMUX": "/tmp/tmux-501/default,1,0"], subject: "# 計画", isInTmux: true),
      Asked(
        toolName: "NotebookEdit", toolInput: ["notebook_path": "/a\u{7F}.ipynb"],
        subject: "/a\u{7F}.ipynb"),
      Asked(
        toolName: "WebFetch", toolInput: ["url": "https://example.com", "prompt": "要約"],
        subject: "https://example.com"),
      Asked(toolName: "Bash", toolInput: ["command": "ls"], subject: "ls", subagentId: "a-1"),
    ]
    serve()
    mac.access.setEnabled(false)
    var requests: [AgentRequestReport.Request?] = []
    try receiveReports { requests.append(AgentRequestReport($0)?.request) }
    for (index, item) in cases.enumerated() {
      let outcome = ControlProcess.run(
        Self.program, ["claude"], env: environment(item.env),
        stdin: String(
          bytes: try hookInput(
            item.toolName, item.toolInput, item.subagentId.map { ["agent_id": $0] } ?? [:]),
          encoding: .utf8))
      XCTAssertEqual([outcome.stdout, String(outcome.status)], ["", "0"], item.toolName)
      pumpMain(until: { requests.count > index }, "始まりの報告が届かない")
      let request = try XCTUnwrap(requests[index], item.toolName)
      XCTAssertEqual([request.sessionId, request.toolName], ["s-1", item.toolName])
      XCTAssertEqual(request.subject, item.subject, item.toolName)
      XCTAssertEqual(request.background, item.background, item.toolName)
      XCTAssertEqual(request.isInTmux, item.isInTmux, item.toolName)
      XCTAssertEqual(request.subagentId, item.subagentId, item.toolName)
    }
  }
}
