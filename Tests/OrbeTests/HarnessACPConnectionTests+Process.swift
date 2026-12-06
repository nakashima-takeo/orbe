import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessProcess` の異常終了理由・UTF-8 末尾保持・環境変数分離・サイズ上限超過を守る。
extension HarnessACPConnectionTests {
  /// 子クラッシュ時に保留 RPC が終了コード付きで失敗し、2000B 末尾で分断された UTF-8 先頭継続バイトを捨てる。
  func testCrashReportsExitCodeAndDecodesTruncatedUtf8Stderr() throws {
    let script = try HarnessTestSupport.makePythonScript(
      named: "crash_utf8.py",
      body: """
        import json, sys
        for line in sys.stdin:
          msg = json.loads(line)
          m = msg.get("method")
          if m == "initialize":
            print(json.dumps({"jsonrpc":"2.0","id":msg["id"],"result":{"protocolVersion":1,
              "agentCapabilities":{"sessionCapabilities":{"resume":{},"systemPrompt":{}}}}}), flush=True)
          elif m == "session/new":
            print(json.dumps({"jsonrpc":"2.0","id":msg["id"],"result":{"sessionId":"s1"}}), flush=True)
          elif m == "session/prompt":
            # 3 バイト文字「あ」(E3 81 82) が 2000 バイト境界で分断されるよう末尾を調整する。
            sys.stderr.buffer.write(b"x" * 100 + "あ".encode("utf-8") * 667)
            sys.stderr.buffer.flush()
            sys.exit(42)
        """
    )
    let conn = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(executable: script, timing: HarnessTestSupport.shortTiming),
        events: HarnessTestSupport.makeEvents()
      )
    }
    defer { HarnessTestSupport.closeConnection(conn) }

    do {
      _ = try HarnessTestSupport.awaitResult { try await conn.prompt("boom") }
      XCTFail("クラッシュ時に prompt() が成功した")
    } catch HarnessACPError.processExited(let reason) {
      XCTAssertNil(reason.cause)
      XCTAssertEqual(reason.exitCode, 42)
      XCTAssertFalse(reason.stderrTail.hasPrefix("\u{FFFD}"), "先頭の不完全 UTF-8 継続バイトは除去される")
      XCTAssertTrue(reason.stderrTail.hasSuffix("あああ"))
    }
  }

  /// `stdout` EOF 後の居座りは `.stdoutEOFTimedOut` で停止し、`waitingExit` 中の `close()` は `.requested` で即停止する。
  func testStdoutEofTimeoutAndEarlyCloseWithRequestedCause() throws {
    let eofFlag = TestScratch.caseDir.appendingPathComponent("eof-ready").path
    let eofScript = try makeStdoutCloseScript(named: "stdout_eof.py", flagPath: nil)
    let eofConn = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(
          executable: eofScript,
          timing: HarnessTestSupport.shortTiming
        ),
        events: HarnessTestSupport.makeEvents()
      )
    }
    do {
      _ = try HarnessTestSupport.awaitResult { try await eofConn.prompt("close_stdout") }
      XCTFail("stdout EOF 待機超過で失敗するはず")
    } catch HarnessACPError.processExited(let reason) {
      XCTAssertEqual(reason.cause, .stdoutEOFTimedOut)
    }

    let longWait = HarnessProcess.Timing(killGrace: 0.2, drainGrace: 0.2, exitWaitGrace: 30)
    let earlyExit = LockedBox<HarnessACPExitReason?>(nil)
    let earlyScript = try makeStdoutCloseScript(named: "stdout_eof_flag.py", flagPath: eofFlag)
    let waitConn = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(executable: earlyScript, timing: longWait),
        events: HarnessTestSupport.makeEvents(onExit: { earlyExit.set($0) })
      )
    }
    Task { _ = try? await waitConn.prompt("close_stdout") }
    pumpMain(until: { FileManager.default.fileExists(atPath: eofFlag) })
    HarnessTestSupport.closeConnection(waitConn)
    pumpMain(until: { earlyExit.get() != nil }, "waitingExit 中の close() が 30s 猶予を待たず停止する")
    XCTAssertEqual(earlyExit.get()?.cause, .requested)
  }

  /// `stdin` 破損は後続の停止要求で上書きされず最初の原因 `.stdinBroken` を保持する。
  func testStdinBrokenPreservesFirstCause() throws {
    let stdinClosedFlag = TestScratch.caseDir.appendingPathComponent("stdin-closed").path
    let stdinScript = try HarnessTestSupport.makePythonScript(
      named: "close_stdin.py",
      body: """
        import os, time
        os.close(0)
        tmp = \(pythonLiteral(stdinClosedFlag)) + ".tmp"
        with open(tmp, "w") as f:
          f.write("1")
        os.replace(tmp, \(pythonLiteral(stdinClosedFlag)))
        time.sleep(20)
        """
    )
    let queue = DispatchQueue(label: "test.harness.stdinbroken")
    let exitBox = LockedBox<HarnessACPExitReason?>(nil)
    let proc = try HarnessProcess.launch(
      HarnessProcess.LaunchSpec(
        executable: stdinScript,
        arguments: [],
        cwd: TestScratch.caseDir.path,
        environment: ["PATH": "/usr/bin:/bin"],
        timing: HarnessTestSupport.shortTiming
      ),
      queue: queue
    )
    proc.start(onLine: { _ in }, onExit: { exitBox.set($0) })
    pumpMain(until: { FileManager.default.fileExists(atPath: stdinClosedFlag) })
    let wrote = queue.sync { proc.write(Data("ping\n".utf8)) }
    XCTAssertFalse(wrote)
    HarnessTestSupport.awaitVoid { await proc.terminate(cause: .requested) }
    XCTAssertEqual(exitBox.get()?.cause, .stdinBroken(EPIPE), "最初の原因が .requested で上書きされない")
  }

  private func makeStdoutCloseScript(named name: String, flagPath: String?) throws -> String {
    let writeFlag =
      flagPath.map { path in
        """
            tmp = \(pythonLiteral(path)) + ".tmp"
            with open(tmp, "w") as f: f.write("1")
            os.replace(tmp, \(pythonLiteral(path)))
        """
      } ?? ""
    return try HarnessTestSupport.makePythonScript(
      named: name,
      body: """
        import json, os, sys, time
        for line in sys.stdin:
          msg = json.loads(line)
          m = msg.get("method")
          if m == "initialize":
            caps = {"sessionCapabilities":{"resume":{},"systemPrompt":{}}}
            res = {"protocolVersion":1,"agentCapabilities":caps}
            print(json.dumps({"jsonrpc":"2.0","id":msg["id"],"result":res}), flush=True)
          elif m == "session/new":
            print(json.dumps({"jsonrpc":"2.0","id":msg["id"],"result":{"sessionId":"s1"}}), flush=True)
          elif m == "session/prompt":
            os.close(1)
        \(writeFlag)
            time.sleep(20)
        """
    )
  }

  /// ACP 子プロセスから Orbe マーカー・実行トークン・親セッション継承マーカーが除去され、
  /// 通常変数が維持され、`/` 無しコマンド名が渡された `environment["PATH"]` から解決される。
  func testChildEnvironmentStripsMarkersAndResolvesFromCustomPath() throws {
    let binDir = TestScratch.caseDir.appendingPathComponent("custom-bin")
    try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
    let link = binDir.appendingPathComponent("fake-acp-alias")
    try FileManager.default.createSymbolicLink(
      atPath: link.path,
      withDestinationPath: HarnessTestSupport.fakeACPPath
    )
    let envDump = TestScratch.caseDir.appendingPathComponent("env.json").path

    var inputEnv: [String: String] = [
      "PATH": binDir.path,
      "KEEP_CUSTOM_AUTH": "token-ok",
      "ORBE_RUN_TOKEN": "run-secret",
      "ORBE_RUN_TOOLS": "list_tabs",
    ]
    for key in OrbeRuntimeEnv.markerNames + OrbeRuntimeEnv.inheritedSessionMarkers {
      inputEnv[key] = "leaked"
    }

    let conn = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(
          executable: "fake-acp-alias",
          arguments: ["--dump-env", envDump],
          environment: inputEnv
        ),
        events: HarnessTestSupport.makeEvents()
      )
    }
    HarnessTestSupport.closeConnection(conn)

    let dumped = try XCTUnwrap(HarnessTestSupport.readJSON(atPath: envDump).objectValue)
    let expectedStripped =
      OrbeRuntimeEnv.markerNames + OrbeRuntimeEnv.inheritedSessionMarkers + [
        "ORBE_RUN_TOKEN", "ORBE_RUN_TOOLS",
      ]
    for key in expectedStripped {
      XCTAssertNil(dumped[key], "\(key) は子プロセスへ渡されない")
    }
    XCTAssertEqual(dumped["KEEP_CUSTOM_AUTH"]?.stringValue, "token-ok")
    XCTAssertEqual(dumped["PATH"]?.stringValue, binDir.path)

    do {
      _ = try HarnessTestSupport.awaitResult {
        try await HarnessACPConnection.start(
          HarnessTestSupport.makeOptions(
            executable: "missing-acp-binary",
            environment: ["PATH": binDir.path]
          ),
          events: HarnessTestSupport.makeEvents()
        )
      }
      XCTFail("存在しないコマンドで成功した")
    } catch let error as HarnessACPError {
      XCTAssertEqual(error, .executableNotFound("missing-acp-binary"))
    }
  }

  /// 改行ありの `stdout` 32 MiB 超行と `stdin` 32 MiB 超滞留で即座に停止し、該当の停止原因を返す。
  func testProcessStopsOnOversizedStdoutLineAndStdinBuffer() throws {
    let overLineScript = try HarnessTestSupport.makePythonScript(
      named: "over_stdout.py",
      body: """
        import sys, time
        chunk = b"a" * (1024 * 1024)
        for _ in range(32):
          sys.stdout.buffer.write(chunk)
        sys.stdout.buffer.write(b"x\\n")
        sys.stdout.buffer.flush()
        time.sleep(20)
        """
    )
    let outQueue = DispatchQueue(label: "test.harness.overout")
    let outExit = LockedBox<HarnessACPExitReason?>(nil)
    let outLines = LockedBox(0)
    let outProc = try HarnessProcess.launch(
      HarnessProcess.LaunchSpec(
        executable: overLineScript,
        arguments: [],
        cwd: TestScratch.caseDir.path,
        environment: ["PATH": "/usr/bin:/bin"],
        timing: HarnessTestSupport.shortTiming
      ),
      queue: outQueue
    )
    outProc.start(
      onLine: { _ in outLines.mutate { $0 += 1 } },
      onExit: { outExit.set($0) }
    )
    pumpMain(until: { outExit.get() != nil }, timeout: 15, "stdout 行長超過で停止する")
    XCTAssertEqual(outExit.get()?.cause, .stdoutLineLimitExceeded)
    XCTAssertEqual(outLines.get(), 0, "上限超過行は onLine へ渡されない")

    let idleScript = try HarnessTestSupport.makePythonScript(
      named: "idle_stdin.py",
      body: "import time\ntime.sleep(20)\n"
    )
    let inQueue = DispatchQueue(label: "test.harness.overin")
    let inExit = LockedBox<HarnessACPExitReason?>(nil)
    let inProc = try HarnessProcess.launch(
      HarnessProcess.LaunchSpec(
        executable: idleScript,
        arguments: [],
        cwd: TestScratch.caseDir.path,
        environment: ["PATH": "/usr/bin:/bin"],
        timing: HarnessTestSupport.shortTiming
      ),
      queue: inQueue
    )
    inProc.start(onLine: { _ in }, onExit: { inExit.set($0) })
    let oversized = Data(repeating: 0x61, count: HarnessProcess.maxStdinBufferBytes + 1)
    let wrote = inQueue.sync { inProc.write(oversized) }
    XCTAssertFalse(wrote)
    pumpMain(until: { inExit.get() != nil }, "stdin 滞留超過で停止する")
    XCTAssertEqual(inExit.get()?.cause, .stdinBufferLimitExceeded)
  }
}
