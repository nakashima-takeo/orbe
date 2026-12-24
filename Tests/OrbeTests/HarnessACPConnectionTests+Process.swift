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

  /// `stdout` EOF 後の居座りは `exitWaitGrace` 満了で `.stdoutEOFTimedOut` になり、
  /// `waitingExit` 遷移確定後の早期 `terminate(.requested)` は `.requested` で即停止する。
  func testStdoutEofTimeoutAndEarlyCloseWithRequestedCause() throws {
    let script = try HarnessTestSupport.makePythonScript(
      named: "stdout_eof.py",
      body: "import os, time\nos.close(1)\ntime.sleep(20)\n"
    )
    let clock = ManualClock()
    let timing = HarnessProcess.Timing(killGrace: 10, drainGrace: 10, exitWaitGrace: 30)

    let timers1 = clock.makeTimers()
    let exit1 = LockedBox<HarnessACPExitReason?>(nil)
    let proc1 = try HarnessProcess.launch(
      HarnessProcess.LaunchSpec(
        executable: script, arguments: [], cwd: TestScratch.caseDir.path,
        environment: ["PATH": "/usr/bin:/bin"], timing: timing),
      queue: DispatchQueue(label: "test.harness.eof.timeout"),
      clock: timers1.clock
    )
    proc1.start(onLine: { _ in }, onExit: { exit1.set($0) })
    let wait1 = try XCTUnwrap(
      clock.awaitReservation { $0.owner == timers1.id }, "exitWaitGrace 予約が張られる")
    XCTAssertNil(exit1.get(), "猶予満了前は終了しない")
    clock.advance(to: wait1.deadline)
    pumpMain(until: { exit1.get() != nil }, "猶予満了で SIGTERM 停止する")
    XCTAssertEqual(exit1.get()?.cause, .stdoutEOFTimedOut)

    let timers2 = clock.makeTimers()
    let exit2 = LockedBox<HarnessACPExitReason?>(nil)
    let proc2 = try HarnessProcess.launch(
      HarnessProcess.LaunchSpec(
        executable: script, arguments: [], cwd: TestScratch.caseDir.path,
        environment: ["PATH": "/usr/bin:/bin"], timing: timing),
      queue: DispatchQueue(label: "test.harness.eof.early"),
      clock: timers2.clock
    )
    proc2.start(onLine: { _ in }, onExit: { exit2.set($0) })
    let wait2 = try XCTUnwrap(
      clock.awaitReservation { $0.owner == timers2.id }, "親が waitingExit へ遷移した後に予約される")
    HarnessTestSupport.awaitVoid { await proc2.terminate(cause: .requested) }
    XCTAssertFalse(clock.isScheduled(wait2), "早期停止で exitWaitGrace 予約が取り消される")
    XCTAssertEqual(exit2.get()?.cause, .requested)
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

  /// ACP 子プロセスは渡された環境をそのまま受け取り、`/` 無しコマンド名はその `PATH` から解決される。環境の指定が
  /// 無ければ、Orbe マーカー・親セッション継承マーカーを除去した自プロセスの環境を受け取る。
  func testChildEnvironmentIsPassedThroughOrStrippedOfMarkersWhenUnspecified() throws {
    let binDir = TestScratch.caseDir.appendingPathComponent("custom-bin")
    try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
    let link = binDir.appendingPathComponent("fake-acp-alias")
    try FileManager.default.createSymbolicLink(
      atPath: link.path,
      withDestinationPath: HarnessTestSupport.fakeACPPath
    )
    let envDump = TestScratch.caseDir.appendingPathComponent("env.json").path

    let inputEnv = [
      "PATH": binDir.path,
      "KEEP_CUSTOM_AUTH": "token-ok",
      "ORBE_SOCK": "/this/orbe/control.sock",
    ]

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
    for (key, value) in inputEnv {
      XCTAssertEqual(dumped[key]?.stringValue, value, key)
    }

    let markers = OrbeRuntimeEnv.markerNames + OrbeRuntimeEnv.inheritedSessionMarkers
    TestEnvironment.set(Dictionary(uniqueKeysWithValues: markers.map { ($0, "leaked") }))
    let ownEnvDump = TestScratch.caseDir.appendingPathComponent("own-env.json").path
    let ownEnvConn = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(
          arguments: ["--dump-env", ownEnvDump], environment: nil),
        events: HarnessTestSupport.makeEvents()
      )
    }
    HarnessTestSupport.closeConnection(ownEnvConn)
    let ownEnv = try XCTUnwrap(HarnessTestSupport.readJSON(atPath: ownEnvDump).objectValue)
    for key in markers {
      XCTAssertNil(ownEnv[key], "\(key) は子プロセスへ渡されない")
    }
    XCTAssertNotNil(ownEnv["PATH"])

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
