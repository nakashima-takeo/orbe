import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `orbe-mcp --relay` の CLI 境界（既存経路非評価・終了コード・`stdout` `EPIPE`・上流エラー伝播）を守る。
extension HarnessMCPServerTests {
  /// `--relay` は `ORBE_RUN_TOKEN`/`ORBE_TAB`/無効 `ORBE_STATE_DIR` や detached 状態に影響されず中継し、
  /// 引数不正は終了コード `2`、パス長超過・接続失敗は終了コード `1` を返す。
  func testRelayBypassesControlEnvAndReportsArgumentAndConnectExitCodes() throws {
    let server = try HarnessMCPServer(
      exposure: HarnessTestSupport.makeRootExposure(),
      relayBinaryPath: HarnessTestSupport.orbeMcpPath
    )
    defer { server.close() }

    let relayURL = URL(fileURLWithPath: HarnessTestSupport.orbeMcpPath)
    let pollEnv = [
      "PATH": "/usr/bin:/bin",
      "ORBE_STATE_DIR": TestScratch.caseDir.appendingPathComponent("no-such-state").path,
      "ORBE_RUN_TOKEN": "should-be-ignored",
      "ORBE_RUN_TOOLS": "list_tabs",
      "ORBE_TAB": "999999",
    ]
    let ping = #"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{}}"# + "\n"
    let ok = ControlProcess.runDetached(
      relayURL,
      ["--relay", server.socketPath],
      env: pollEnv,
      stdin: ping,
      child: .newGroup
    )
    XCTAssertEqual(ok.status, 0, "stderr: \(ok.stderr)")
    let parsed = try XCTUnwrap(HarnessJSONValue.parse(line: Data(ok.stdout.utf8)))
    XCTAssertEqual(
      parsed["result"]?["tools"]?.arrayValue?.compactMap { $0["name"]?.stringValue },
      ["Skill", "Agent", "ListModels", "AskParent", "AskUserQuestion"]
    )

    for badArgs in [["--relay"], ["--relay", ""], ["--relay", server.socketPath, "extra"]] {
      let res = ControlProcess.run(relayURL, badArgs, env: ["PATH": "/usr/bin:/bin"], stdin: "")
      XCTAssertEqual(res.status, 2, "args=\(badArgs): 終了コード 2 を期待")
      XCTAssertFalse(res.stderr.isEmpty)
    }

    let missingSock = TestScratch.root.appendingPathComponent("hm.sock").path
    let missing = ControlProcess.run(
      relayURL, ["--relay", missingSock], env: ["PATH": "/usr/bin:/bin"], stdin: ""
    )
    XCTAssertEqual(missing.status, 1)
    XCTAssertFalse(missing.stderr.isEmpty)

    let tooLong = "/" + String(repeating: "x", count: HarnessSocketDirectory.sunPathCapacity)
    let over = ControlProcess.run(
      relayURL, ["--relay", tooLong], env: ["PATH": "/usr/bin:/bin"], stdin: ""
    )
    XCTAssertEqual(over.status, 1)
    XCTAssertFalse(over.stderr.isEmpty)
  }

  /// `stdout` の `EPIPE` は無出力かつ終了コード `0` で終了する。
  func testRelayExitsZeroOnStdoutEpipe() throws {
    let sock = TestScratch.root.appendingPathComponent("he.sock").path
    let listener = try bindTemporaryUnixListener(at: sock)
    defer {
      Darwin.close(listener)
      _ = unlink(sock)
    }
    DispatchQueue.global().async {
      let cfd = accept(listener, nil, nil)
      guard cfd >= 0 else { return }
      var one: Int32 = 1
      _ = setsockopt(cfd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
      let payload = [UInt8](repeating: 0x41, count: 64 * 1024)
      for _ in 0..<8 {
        guard Darwin.write(cfd, payload, payload.count) > 0 else { break }
      }
      Darwin.close(cfd)
    }

    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: HarnessTestSupport.orbeMcpPath)
    proc.arguments = ["--relay", sock]
    proc.environment = ["PATH": "/usr/bin:/bin"]
    let inPipe = Pipe()
    let outPipe = Pipe()
    let errPipe = Pipe()
    defer { try? inPipe.fileHandleForWriting.close() }
    proc.standardInput = inPipe
    proc.standardOutput = outPipe
    proc.standardError = errPipe
    try proc.run()
    defer {
      if proc.isRunning { proc.terminate() }
    }
    try outPipe.fileHandleForReading.close()
    let capturedErr = LockedBox<Data?>(nil)
    DispatchQueue.global().async {
      capturedErr.set(errPipe.fileHandleForReading.readDataToEndOfFile())
    }
    pumpMain(until: { !proc.isRunning && capturedErr.get() != nil })
    guard !proc.isRunning else { return XCTFail("orbe-mcp がタイムアウト後も実行中") }
    XCTAssertEqual(proc.terminationStatus, 0, "stdout EPIPE は終了コード 0")
    XCTAssertEqual(String(bytes: capturedErr.get() ?? Data(), encoding: .utf8), "")
  }

  /// `stdin` の `read` 失敗（ディレクトリ入力による `EISDIR`）は stderr 出力と終了コード `1` で終了する。
  func testRelayExitsOneOnStdinReadError() throws {
    let sock = TestScratch.root.appendingPathComponent("hr.sock").path
    let listener = try bindTemporaryUnixListener(at: sock)
    defer {
      Darwin.close(listener)
      _ = unlink(sock)
    }
    DispatchQueue.global().async {
      let cfd = accept(listener, nil, nil)
      guard cfd >= 0 else { return }
      var buf = [UInt8](repeating: 0, count: 64)
      while Darwin.read(cfd, &buf, buf.count) > 0 {}
      Darwin.close(cfd)
    }

    let dirFD = Darwin.open(TestScratch.caseDir.path, O_RDONLY)
    guard dirFD >= 0 else { return XCTFail("ディレクトリ fd の open に失敗: errno=\(errno)") }
    let dirHandle = FileHandle(fileDescriptor: dirFD, closeOnDealloc: true)
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: HarnessTestSupport.orbeMcpPath)
    proc.arguments = ["--relay", sock]
    proc.environment = ["PATH": "/usr/bin:/bin"]
    let stderrPipe = Pipe()
    proc.standardInput = dirHandle
    proc.standardOutput = FileHandle.nullDevice
    proc.standardError = stderrPipe
    try proc.run()
    defer {
      if proc.isRunning { proc.terminate() }
    }
    let capturedErr = LockedBox<Data?>(nil)
    DispatchQueue.global().async {
      capturedErr.set(stderrPipe.fileHandleForReading.readDataToEndOfFile())
    }
    pumpMain(until: { !proc.isRunning && capturedErr.get() != nil })
    guard !proc.isRunning else { return XCTFail("orbe-mcp がタイムアウト後も実行中") }
    XCTAssertEqual(proc.terminationStatus, 1, "stdin read 失敗は終了コード 1")
    let text = String(bytes: capturedErr.get() ?? Data(), encoding: .utf8) ?? ""
    XCTAssertFalse(text.isEmpty)
  }
}
