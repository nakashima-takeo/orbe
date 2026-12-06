import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessACPConnection`・`HarnessProcess` の追加境界（絶対パス解決、ハンドシェイク未確立遮断、
/// 再開モデル省略・フォールバック、`drainGrace`・`stdinBroken` 孫停止、`stdin` 分割書込、`posix_spawn` 境界）を守る。
extension HarnessACPConnectionTests {
  /// 相対実行ファイルパスおよび `PATH` 内の空セグメント・相対ディレクトリを解決対象から除外する。
  func testResolveExecutableRejectsRelativePathsAndRelativeOrEmptyPathSegments() throws {
    let binDir = TestScratch.caseDir.appendingPathComponent("abs-bin")
    try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
    let tool = binDir.appendingPathComponent("my-cli")
    try Data("#!/bin/sh\nexit 0\n".utf8).write(to: tool)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)

    let savedCwd = FileManager.default.currentDirectoryPath
    XCTAssertTrue(FileManager.default.changeCurrentDirectoryPath(binDir.path))
    defer { _ = FileManager.default.changeCurrentDirectoryPath(savedCwd) }

    XCTAssertNil(HarnessProcess.resolveExecutable("./my-cli", path: binDir.path))
    XCTAssertNil(HarnessProcess.resolveExecutable("my-cli", path: ""))
    XCTAssertNil(HarnessProcess.resolveExecutable("my-cli", path: ":."))
    XCTAssertEqual(
      HarnessProcess.resolveExecutable("my-cli", path: ":.:\(binDir.path)"), tool.path)
    XCTAssertEqual(HarnessProcess.resolveExecutable(tool.path, path: nil), tool.path)

    // 親ディレクトリへ移し、実在する名前付き相対パス abs-bin/my-cli が除外されることを検証する。
    XCTAssertTrue(FileManager.default.changeCurrentDirectoryPath(TestScratch.caseDir.path))
    XCTAssertNil(HarnessProcess.resolveExecutable("abs-bin/my-cli", path: binDir.path))
    XCTAssertNil(HarnessProcess.resolveExecutable("my-cli", path: "abs-bin"))
    XCTAssertEqual(
      HarnessProcess.resolveExecutable("my-cli", path: "abs-bin:\(binDir.path)"), tool.path)
  }

  /// 接続確立前に受信した `session/update` は配送せず（`config_option_update` の内部キャッシュのみ保持）、
  /// `session/request_permission` には `cancelled` を即時応答して `onPermission` を起動しない。
  func testHandshakeSuppressesPreEstablishedUpdatesAndCancelsPermission() throws {
    let permOutcomePath = TestScratch.caseDir.appendingPathComponent("pre-perm.json").path
    let script = try HarnessTestSupport.makePythonScript(
      named: "pre_established.py",
      body: """
        import json, os, sys
        pending_new = None
        for line in sys.stdin:
          msg = json.loads(line)
          m = msg.get("method")
          mid = msg.get("id")
          if m == "initialize":
            res = {"protocolVersion":1,"agentCapabilities":{"sessionCapabilities":{"resume":{},"systemPrompt":{}}}}
            print(json.dumps({"jsonrpc":"2.0","id":mid,"result":res}), flush=True)
          elif m == "session/new":
            print(json.dumps({"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s1",
              "update":{"sessionUpdate":"config_option_update","configOptions":[
                {"id":"model","name":"Model","category":"model","type":"select","currentValue":"m-cached",
                 "options":[{"value":"m-cached","name":"Cached"}]}]}}}), flush=True)
            print(json.dumps({"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s1",
              "update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"early"}}}}), flush=True)
            print(json.dumps({"jsonrpc":"2.0","id":"pre-p","method":"session/request_permission",
              "params":{"sessionId":"s1","toolCall":{"toolCallId":"t1","title":"early"},"options":[]}}), flush=True)
            pending_new = mid
          elif mid == "pre-p" and "result" in msg:
            tmp = \(pythonLiteral(permOutcomePath)) + ".tmp"
            with open(tmp, "w") as f: json.dump(msg["result"], f)
            os.replace(tmp, \(pythonLiteral(permOutcomePath)))
            print(json.dumps({"jsonrpc":"2.0","id":pending_new,"result":{"sessionId":"s1"}}), flush=True)
          elif m == "session/prompt":
            print(json.dumps({"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s1",
              "update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"after"}}}}), flush=True)
            print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{"stopReason":"end_turn"}}), flush=True)
        """
    )
    let updates = LockedBox<[String]>([])
    let permCalled = LockedBox(false)
    let queue = DispatchQueue(label: "test.harness.preestablished")
    let conn = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(executable: script, deliveryQueue: queue),
        events: HarnessTestSupport.makeEvents(
          onUpdate: {
            if case .agentMessageChunk(let t) = $0 { updates.mutate { $0.append(t) } }
          },
          onPermission: { _ in
            permCalled.set(true)
            return .selected(optionId: "allow")
          })
      )
    }
    defer { HarnessTestSupport.closeConnection(conn) }

    HarnessTestSupport.drainQueue(queue)
    XCTAssertEqual(updates.get(), [], "確立前の agent_message_chunk は配送されない")
    XCTAssertFalse(permCalled.get(), "確立前の許可要求で onPermission を起動しない")
    XCTAssertEqual(conn.modelChoice()?.currentValue, "m-cached", "内部モデルキャッシュのみ保持する")
    let recorded = try HarnessTestSupport.readJSON(atPath: permOutcomePath)
    XCTAssertEqual(recorded["outcome"]?["outcome"]?.stringValue, "cancelled")

    // 確立後の通常 prompt では update が配送される（対照確認）。
    let stop = try HarnessTestSupport.awaitResult { try await conn.prompt("go") }
    XCTAssertEqual(stop, .endTurn)
    XCTAssertEqual(updates.get(), ["after"])
  }

  /// 初期モデルが現在値と一致すれば `set_config_option` を省略し、`.fallbackToCurrent` では
  /// 項目不在・選択肢外・RPC 拒否でフォールバックしつつ応答破損（`.invalidResponse`）は再送出する。
  func testInitialModelSkipsMatchingAndFallbacksOnResumeWhilePropagatingInvalidResponse() throws {
    let countPath = TestScratch.caseDir.appendingPathComponent("set-count.txt").path
    let script = try makeInitialModelScript(countPath: countPath)

    func startCase(modeArg: String, requested: String, mode: HarnessACPInitialModelMode) throws
      -> HarnessACPConnectionInfo
    {
      _ = unlink(countPath)
      let conn = try HarnessTestSupport.awaitResult {
        try await HarnessACPConnection.start(
          HarnessTestSupport.makeOptions(
            executable: script, arguments: [modeArg], initialModel: requested,
            initialModelMode: mode),
          events: HarnessTestSupport.makeEvents())
      }
      defer { HarnessTestSupport.closeConnection(conn) }
      return conn.info
    }

    let reqMatch = try startCase(modeArg: "normal", requested: "m1", mode: .required)
    XCTAssertEqual(reqMatch.initialModel, .applied(requested: "m1", actual: "m1"))
    XCTAssertFalse(FileManager.default.fileExists(atPath: countPath), "一致時は RPC 省略")

    let resMatch = try startCase(modeArg: "normal", requested: "m1", mode: .fallbackToCurrent)
    XCTAssertEqual(resMatch.initialModel, .applied(requested: "m1", actual: "m1"))
    XCTAssertFalse(FileManager.default.fileExists(atPath: countPath), "一致時は RPC 省略")

    let noOpt = try startCase(modeArg: "no-opt", requested: "m1", mode: .fallbackToCurrent)
    XCTAssertEqual(
      noOpt.initialModel, .fallback(requested: "m1", actual: nil, reason: .optionUnavailable))

    let notIn = try startCase(modeArg: "normal", requested: "retired", mode: .fallbackToCurrent)
    XCTAssertEqual(
      notIn.initialModel, .fallback(requested: "retired", actual: "m1", reason: .notInOptions))
    XCTAssertFalse(FileManager.default.fileExists(atPath: countPath), "選択肢外は RPC 省略")

    let rejected = try startCase(modeArg: "rpc-err", requested: "m2", mode: .fallbackToCurrent)
    guard case .fallback(requested: "m2", actual: "m1", reason: .rejected)? = rejected.initialModel
    else {
      return XCTFail(
        "RPC 拒否は .fallback(.rejected) になる: \(String(describing: rejected.initialModel))")
    }

    XCTAssertThrowsError(
      try startCase(modeArg: "bad-resp", requested: "m2", mode: .fallbackToCurrent)
    ) { error in
      guard case HarnessACPError.invalidResponse = error else {
        return XCTFail("invalidResponse を期待: \(error)")
      }
    }
  }

  /// パイプ保持孫の `drainGrace` 満了で回収・`SIGKILL` し、`stdinBroken` 後のリーダー自発終了でも
  /// 残存孫へ `SIGTERM` を送って即回収する。
  func testDrainGraceReapsPipeHoldingGrandchildAndStdinBrokenSendsTermToGrandchild() throws {
    let clock = ManualClock()
    let timing = HarnessProcess.Timing(killGrace: 10, drainGrace: 30, exitWaitGrace: 30)

    // (1) SIGTERM 無視で stdout を握る孫 → drainGrace 満了で SIGKILL 回収。
    let gcPidFile = TestScratch.caseDir.appendingPathComponent("drain-gc.pid").path
    let drainReady = TestScratch.caseDir.appendingPathComponent("drain-ready").path
    let drainScript = try HarnessTestSupport.makePythonScript(
      named: "drain_leader.py",
      body: """
        import os, subprocess, sys, time
        gc = subprocess.Popen(["/bin/sh", "-c", "trap '' TERM; : > '\(drainReady)'; exec /bin/sleep 30"],
          stdin=subprocess.DEVNULL)
        tmp = \(pythonLiteral(gcPidFile)) + ".tmp"
        with open(tmp, "w") as f: f.write(str(gc.pid))
        os.replace(tmp, \(pythonLiteral(gcPidFile)))
        while not os.path.exists(\(pythonLiteral(drainReady))):
          time.sleep(0.01)
        sys.exit(0)
        """
    )
    let timers1 = clock.makeTimers()
    let exit1 = LockedBox<HarnessACPExitReason?>(nil)
    let proc1 = try HarnessProcess.launch(
      .init(
        executable: drainScript, arguments: [], cwd: TestScratch.caseDir.path,
        environment: ["PATH": "/usr/bin:/bin"], timing: timing),
      queue: DispatchQueue(label: "test.harness.drain"), clock: timers1.clock)
    proc1.start(onLine: { _ in }, onExit: { exit1.set($0) })
    let gcPid = try HarnessTestSupport.waitForPid(atPath: gcPidFile)
    defer { _ = kill(gcPid, SIGKILL) }
    pumpMain(until: { FileManager.default.fileExists(atPath: drainReady) }, "孫が trap 設定")
    let drainRes = try XCTUnwrap(
      clock.awaitReservation { $0.owner == timers1.id }, "drainGrace 予約が張られる")
    XCTAssertNil(exit1.get(), "猶予満了前は未終了")
    XCTAssertFalse(HarnessTestSupport.isProcessGone(gcPid), "前提: 孫が pipe を握って生存")
    clock.advance(to: drainRes.deadline)
    pumpMain(until: { exit1.get() != nil }, "drainGrace 満了で終了")
    XCTAssertTrue(HarnessTestSupport.waitForProcessExit(gcPid), "孫が SIGKILL で回収される")

    // (2) stdinBroken 後のリーダー自発終了でも孫へ SIGTERM が届き drainGrace を待たず終わる。
    try assertStdinBrokenLeaderExitSendsTermToGrandchild(clock: clock, timing: timing)
  }

  /// パイプ容量（64 KiB）超の `stdin` 非同期分割書込が欠損なく届き、書込待機・一時停止中の `terminate` で
  /// `closeStdin()` がクラッシュせず回収される。
  func testStdinBackpressureSplitsLargeWriteAndClosesSuspendedSourceSafely() throws {
    let readFlag = TestScratch.caseDir.appendingPathComponent("start-read.flag").path
    let holdFlag = TestScratch.caseDir.appendingPathComponent("hold-read.flag").path
    let script = try HarnessTestSupport.makePythonScript(
      named: "stdin_backpressure.py",
      body: """
        import json, os, sys, time
        while not os.path.exists(\(pythonLiteral(readFlag))):
          time.sleep(0.01)
        line = sys.stdin.buffer.readline()
        expected = b"0123456789abcdef" * (32 * 1024) + b"\\n"
        print(json.dumps({"len": len(line), "match": line == expected}), flush=True)
        tmp = \(pythonLiteral(holdFlag)) + ".tmp"
        with open(tmp, "w") as f: f.write("1")
        os.replace(tmp, \(pythonLiteral(holdFlag)))
        time.sleep(20)
        """
    )
    let queue = DispatchQueue(label: "test.harness.stdin.bp")
    let received = LockedBox<Data?>(nil)
    let proc = try HarnessProcess.launch(
      .init(
        executable: script, arguments: [], cwd: TestScratch.caseDir.path,
        environment: ["PATH": "/usr/bin:/bin"], timing: HarnessTestSupport.shortTiming),
      queue: queue)
    proc.start(onLine: { received.set($0) }, onExit: { _ in })

    let payload = Data((String(repeating: "0123456789abcdef", count: 32 * 1024) + "\n").utf8)
    XCTAssertTrue(queue.sync { proc.write(payload) })
    try Data("1".utf8).write(to: URL(fileURLWithPath: readFlag))
    pumpMain(until: { received.get() != nil }, "512 KiB 行の全量読み取り結果が返る")
    let parsed = try XCTUnwrap(received.get().flatMap { HarnessJSONValue.parse(line: $0) })
    XCTAssertEqual(parsed["len"]?.intValue, Int64(payload.count))
    XCTAssertEqual(parsed["match"], .bool(true), "分割書込でバイト欠損・重複・ズレが起きない")
    pumpMain(until: { FileManager.default.fileExists(atPath: holdFlag) })

    // suspend 状態の write source を安全に閉じて回収できる。
    HarnessTestSupport.awaitVoid { await proc.terminate(cause: .requested) }

    // 再度起動し、未読（active write source）状態のまま terminate しても安全に閉じられる。
    _ = unlink(readFlag)
    let proc2 = try HarnessProcess.launch(
      .init(
        executable: script, arguments: [], cwd: TestScratch.caseDir.path,
        environment: ["PATH": "/usr/bin:/bin"], timing: HarnessTestSupport.shortTiming),
      queue: queue)
    proc2.start(onLine: { _ in }, onExit: { _ in })
    XCTAssertTrue(queue.sync { proc2.write(payload) })
    HarnessTestSupport.awaitVoid { await proc2.terminate(cause: .requested) }
  }

  /// 独自 `posix_spawn` は非標準 fd を継承せず、`SIGPIPE` を `SIG_DFL` へ復帰させ、
  /// 存在しない絶対パスは `.spawnFailed(errno: ENOENT)` を返す。
  func testPosixSpawnClosesExtraFdsRestoresSigpipeAndReportsMissingAbsolutePath() throws {
    var fds: [Int32] = [0, 0]
    XCTAssertEqual(pipe(&fds), 0)
    defer { fds.forEach { Darwin.close($0) } }

    let fdLines = LockedBox<[String]>([])
    let fdExit = LockedBox<HarnessACPExitReason?>(nil)
    let fdProc = try HarnessProcess.launch(
      .init(
        executable: "/bin/sh",
        arguments: ["-c", "/usr/sbin/lsof -a -p $$ -d 0-1023 -F f; true"],
        cwd: TestScratch.caseDir.path,
        environment: ["PATH": "/usr/bin:/bin"],
        timing: HarnessTestSupport.shortTiming),
      queue: DispatchQueue(label: "test.harness.fds"))
    fdProc.start(
      onLine: { data in
        if let line = String(bytes: data, encoding: .utf8), line.hasPrefix("f") {
          fdLines.mutate { $0.append(line) }
        }
      },
      onExit: { fdExit.set($0) })
    pumpMain(until: { fdExit.get() != nil })
    XCTAssertEqual(fdLines.get(), ["f0", "f1", "f2"], "CLOEXEC なしの親 fd を子へ漏らさない")

    let prevPipe = signal(SIGPIPE, SIG_IGN)
    defer { _ = signal(SIGPIPE, prevPipe) }
    let sigExit = LockedBox<HarnessACPExitReason?>(nil)
    let sigProc = try HarnessProcess.launch(
      .init(
        executable: "/bin/sh", arguments: ["-c", "kill -PIPE $$; exit 0"],
        cwd: TestScratch.caseDir.path, environment: ["PATH": "/usr/bin:/bin"],
        timing: HarnessTestSupport.shortTiming),
      queue: DispatchQueue(label: "test.harness.sigpipe"))
    sigProc.start(onLine: { _ in }, onExit: { sigExit.set($0) })
    pumpMain(until: { sigExit.get() != nil })
    XCTAssertEqual(sigExit.get()?.signal, SIGPIPE, "SIGPIPE は既定動作へ復帰する")

    let missing = TestScratch.caseDir.appendingPathComponent("no-such-binary").path
    XCTAssertThrowsError(
      try HarnessProcess.launch(
        .init(
          executable: missing, arguments: [], cwd: TestScratch.caseDir.path,
          environment: ["PATH": "/usr/bin:/bin"], timing: HarnessTestSupport.shortTiming),
        queue: DispatchQueue(label: "test.harness.missing"))
    ) { error in
      XCTAssertEqual(error as? HarnessACPError, .spawnFailed(executable: missing, errno: ENOENT))
    }
  }

  private func assertStdinBrokenLeaderExitSendsTermToGrandchild(
    clock: ManualClock, timing: HarnessProcess.Timing
  ) throws {
    let stdinClosed = TestScratch.caseDir.appendingPathComponent("sb-closed").path
    let allowExit = TestScratch.caseDir.appendingPathComponent("sb-exit").path
    let gcReadyFlag = TestScratch.caseDir.appendingPathComponent("sb-gc-ready").path
    let gcTermFlag = TestScratch.caseDir.appendingPathComponent("sb-gc-term").path
    defer { _ = try? Data("1".utf8).write(to: URL(fileURLWithPath: allowExit)) }
    let script = try HarnessTestSupport.makePythonScript(
      named: "sb_leader.py",
      body: """
        import os, subprocess, sys, time
        gc_cmd = (
          'trap \\': > "$1"; exit 0\\' TERM; : > "$2"; '
          'i=0; while [ "$i" -lt 600 ]; do sleep 0.05; i=$((i+1)); done'
        )
        subprocess.Popen(["/bin/sh", "-c", gc_cmd, "_", \(pythonLiteral(gcTermFlag)), \(pythonLiteral(gcReadyFlag))],
          stdin=subprocess.DEVNULL)
        while not os.path.exists(\(pythonLiteral(gcReadyFlag))):
          time.sleep(0.01)
        os.close(0)
        tmp = \(pythonLiteral(stdinClosed)) + ".tmp"
        with open(tmp, "w") as f: f.write("1")
        os.replace(tmp, \(pythonLiteral(stdinClosed)))
        while not os.path.exists(\(pythonLiteral(allowExit))):
          time.sleep(0.01)
        sys.exit(0)
        """
    )
    let queue = DispatchQueue(label: "test.harness.sb.gc")
    let exitBox = LockedBox<HarnessACPExitReason?>(nil)
    let proc = try HarnessProcess.launch(
      .init(
        executable: script, arguments: [], cwd: TestScratch.caseDir.path,
        environment: ["PATH": "/usr/bin:/bin"], timing: timing),
      queue: queue, clock: clock.makeTimers().clock)
    proc.start(onLine: { _ in }, onExit: { exitBox.set($0) })
    defer {
      let killed = queue.sync { () -> Bool in
        guard exitBox.get() == nil else { return false }
        _ = killpg(proc.pid, SIGKILL)
        return true
      }
      if killed { _ = waitUntil(2) { exitBox.get() != nil } }
    }
    pumpMain(until: { FileManager.default.fileExists(atPath: stdinClosed) })
    XCTAssertFalse(queue.sync { proc.write(Data("x\n".utf8)) })
    try Data("1".utf8).write(to: URL(fileURLWithPath: allowExit))
    pumpMain(until: { exitBox.get() != nil }, "孫へ SIGTERM が届き drainGrace を待たず終了する")
    XCTAssertEqual(exitBox.get()?.cause, .stdinBroken(EPIPE))
    XCTAssertTrue(FileManager.default.fileExists(atPath: gcTermFlag), "孫が SIGTERM を受信した")
  }

  private func makeInitialModelScript(countPath: String) throws -> String {
    try HarnessTestSupport.makePythonScript(
      named: "initial_model.py",
      body: """
        import json, sys
        mode = sys.argv[1]
        opts = [] if mode == "no-opt" else [{
          "id": "model", "name": "Model", "category": "model", "type": "select",
          "currentValue": "m1",
          "options": [{"value": "m1", "name": "M1"}, {"value": "m2", "name": "M2"}]
        }]
        for line in sys.stdin:
          msg = json.loads(line)
          m = msg.get("method")
          mid = msg.get("id")
          if m == "initialize":
            res = {"protocolVersion":1,"agentCapabilities":{"sessionCapabilities":{"resume":{},"systemPrompt":{}}}}
            print(json.dumps({"jsonrpc":"2.0","id":mid,"result":res}), flush=True)
          elif m == "session/new":
            print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{"sessionId":"s1","configOptions":opts}}), flush=True)
          elif m == "session/set_config_option":
            with open(\(pythonLiteral(countPath)), "a") as f: f.write("1")
            if mode == "rpc-err":
              print(json.dumps({"jsonrpc":"2.0","id":mid,"error":{"code":-32602,"message":"retired"}}), flush=True)
            elif mode == "bad-resp":
              print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{"configOptions":"not-an-array"}}), flush=True)
            else:
              opts[0]["currentValue"] = msg["params"]["value"]
              print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{"configOptions":opts}}), flush=True)
        """
    )
  }
}
