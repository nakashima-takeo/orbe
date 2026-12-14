import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessMCPServer` の half-close drain・即時切断・ソケット制約・プロトコルエラー・サイズ上限を守る。
extension HarnessMCPServerTests {
  private struct RelayOutput {
    let code: Int32
    let stdout: String
    let stderr: String
  }

  /// `stdin` EOF（half-close `SHUT_WR`）後も進行中 `tools/call` 応答を書き切ってから切断し、複数接続が干渉しない。
  func testHalfCloseDrainsInFlightToolCallResponseBeforeDisconnect() throws {
    let gate = AsyncGate()
    let server = try HarnessMCPServer(
      exposure: HarnessTestSupport.makeRootExposure(skill: { input in
        if input.skill == "delayed" { _ = await gate.wait() }
        return "ok:\(input.skill)"
      }),
      relayBinaryPath: HarnessTestSupport.orbeMcpPath
    )
    defer { server.close() }

    let req =
      #"{"jsonrpc":"2.0","id":1,"method":"tools/call","#
      + #""params":{"name":"Skill","arguments":{"skill":"delayed"}}}"# + "\n"
    let relay = try startRelayHalfClose(socketPath: server.socketPath, input: req)
    defer { relay.cancelIfRunning() }

    pumpMain(until: { gate.hasEntered }, "half-close 済み relay からの tools/call がサーバーへ届く")
    let other = try RawUnixSocketClient(path: server.socketPath)
    defer { other.close() }
    try sendToolCall(other, id: .int(2), name: "Skill", argsJSON: #"{"skill":"other"}"#)
    XCTAssertEqual(firstText(try other.readJSON()), "ok:other")

    gate.release()
    pumpMain(until: { relay.isFinished }, "応答 drain 後に relay が EOF で終了する")
    let finished = try XCTUnwrap(relay.output())
    XCTAssertEqual(finished.code, 0, "stderr: \(finished.stderr)")
    let parsed = try XCTUnwrap(HarnessJSONValue.parse(line: Data(finished.stdout.utf8)))
    XCTAssertEqual(firstText(parsed), "ok:delayed")
  }

  /// `close()` が進行中呼び出しをキャンセルして即切断し、ソケット（`0600`）を削除する。
  /// また `HarnessSocketDirectory` の専用 `0700` ディレクトリ割当・非空ディレクトリ `cleanup`・
  /// 長さ超過フォールバック、およびパス長超過・中継バイナリ不在の拒否を守る。
  func testServerCloseCancelsInFlightCallsAndCleansUpSocketAndOwnedDir() throws {
    let gate = AsyncGate()
    let server = try HarnessMCPServer(
      exposure: HarnessTestSupport.makeRootExposure(skill: { _ in
        _ = await gate.wait()
        return "never"
      }),
      relayBinaryPath: HarnessTestSupport.orbeMcpPath
    )
    let sockPath = server.socketPath
    XCTAssertEqual(try posixMode(of: sockPath), 0o600)

    let client = try RawUnixSocketClient(path: sockPath)
    defer { client.close() }
    try sendToolCall(client, id: .int(1), name: "Skill", argsJSON: #"{"skill":"wait"}"#)
    pumpMain(until: { gate.hasEntered })

    server.close()
    pumpMain(until: { gate.wasCancelled }, "server.close() は進行中 tools/call をキャンセルする")
    XCTAssertTrue(client.waitForEOF(), "drain せず即切断される")
    XCTAssertFalse(FileManager.default.fileExists(atPath: sockPath))

    try assertSocketDirectoryAllocationAndCleanup()

    let savedOverride = HarnessSocketDirectory.baseOverride
    defer { HarnessSocketDirectory.baseOverride = savedOverride }
    let tooLongBase = URL(fileURLWithPath: "/" + String(repeating: "a", count: 100))
    HarnessSocketDirectory.baseOverride = tooLongBase
    XCTAssertThrowsError(
      try HarnessMCPServer(
        exposure: HarnessTestSupport.makeRootExposure(),
        relayBinaryPath: HarnessTestSupport.orbeMcpPath
      )
    ) { error in
      if case HarnessMCPError.socketPathTooLong = error { return }
      XCTFail("socketPathTooLong を期待したが \(error) だった")
    }

    HarnessSocketDirectory.baseOverride = savedOverride
    let missingPath = TestScratch.caseDir.appendingPathComponent("missing-mcp").path
    XCTAssertThrowsError(
      try HarnessMCPServer(
        exposure: HarnessTestSupport.makeRootExposure(),
        relayBinaryPath: missingPath
      )
    ) { error in
      XCTAssertEqual(error as? HarnessMCPError, .relayBinaryUnavailable)
    }
  }

  /// `initialize` の `protocolVersion` エコーバック/既定値と、不正 JSON・配列 batch・未知メソッドのエラー応答。
  func testMcpProtocolErrorsAndInitializeVersionNegotiation() throws {
    let server = try HarnessMCPServer(
      exposure: HarnessTestSupport.makeRootExposure(),
      relayBinaryPath: HarnessTestSupport.orbeMcpPath
    )
    defer { server.close() }
    let client = try RawUnixSocketClient(path: server.socketPath)
    defer { client.close() }

    try client.sendLine("   \t")
    try client.sendLine(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
    try client.sendLine(#"{"jsonrpc":"2.0","method":"notifications/unknown"}"#)
    try client.sendLine("{broken")
    XCTAssertEqual(try client.readJSON()?["error"]?["code"]?.intValue, -32700)

    try client.sendLine("[]")
    XCTAssertEqual(try client.readJSON()?["error"]?["code"]?.intValue, -32600)

    try client.sendLine(#"{"jsonrpc":"2.0","id":5,"method":"resources/list","params":{}}"#)
    let unknown = try XCTUnwrap(try client.readJSON())
    XCTAssertEqual(unknown["id"], .int(5))
    XCTAssertEqual(unknown["error"]?["code"]?.intValue, -32601)

    let initReq =
      #"{"jsonrpc":"2.0","id":6,"method":"initialize","#
      + #""params":{"protocolVersion":"2024-11-05"}}"#
    try client.sendLine(initReq)
    let echoed = try XCTUnwrap(try client.readJSON())
    XCTAssertEqual(echoed["result"]?["protocolVersion"]?.stringValue, "2024-11-05")
    XCTAssertEqual(echoed["result"]?["serverInfo"]?["name"]?.stringValue, "orbeharness")

    try client.sendLine(#"{"jsonrpc":"2.0","id":7,"method":"initialize","params":{}}"#)
    XCTAssertEqual(try client.readJSON()?["result"]?["protocolVersion"]?.stringValue, "2025-06-18")
  }

  /// 改行あり 16 MiB 超の受信行および 16 MiB 超の応答出力で drain せず即切断し、進行中呼び出しをキャンセルする。
  func testMcpConnectionDisconnectsOnOversizedLineAndOutput() throws {
    let gate = AsyncGate()
    let server = try HarnessMCPServer(
      exposure: HarnessTestSupport.makeRootExposure(skill: { input in
        if input.skill == "hold" {
          _ = await gate.wait()
          return "never"
        }
        return String(repeating: "x", count: HarnessMCPConnection.maxOutBytes)
      }),
      relayBinaryPath: HarnessTestSupport.orbeMcpPath
    )
    defer { server.close() }

    let inClient = try RawUnixSocketClient(path: server.socketPath)
    defer { inClient.close() }
    try sendToolCall(inClient, id: .int(1), name: "Skill", argsJSON: #"{"skill":"hold"}"#)
    pumpMain(until: { gate.hasEntered })
    var oversized = Data(repeating: 0x61, count: HarnessMCPConnection.maxLineBytes + 1)
    oversized.append(0x0A)
    try? inClient.sendRaw(oversized)
    XCTAssertTrue(inClient.waitForEOF(), "16 MiB 超の改行付き行で即切断される")
    pumpMain(until: { gate.wasCancelled }, "上限超過切断で進行中呼び出しもキャンセルされる")

    let outClient = try RawUnixSocketClient(path: server.socketPath)
    defer { outClient.close() }
    try sendToolCall(outClient, id: .int(2), name: "Skill", argsJSON: #"{"skill":"huge"}"#)
    XCTAssertTrue(outClient.waitForEOF(), "16 MiB 超の応答出力で即切断される")
  }

  /// `HarnessMCPConnection` が送信バッファ超過時に `EAGAIN` → `writeSource` で 384 KiB 応答を
  /// 欠損なく分割送出し、half-close を全量 drain して切断し、suspended / active 双方の
  /// `writeSource` 状態で安全に `close()` できることを守る。
  func testMcpConnectionBackpressureSplitsLargeResponseDrainsHalfCloseAndClosesWriteSourceSafely()
    throws
  {
    let payload = String(repeating: "0123456789abcdef", count: 24 * 1024)  // 384 KiB
    let bigSent = LockedBox(false)
    let server = try HarnessMCPServer(
      exposure: HarnessTestSupport.makeRootExposure(skill: { input in
        if input.skill == "big" {
          bigSent.set(true)
          return payload
        }
        return "ok"
      }),
      relayBinaryPath: HarnessTestSupport.orbeMcpPath
    )
    defer { server.close() }

    // 1. 遅延読取（小受信バッファ + half-close）で EAGAIN 分割送出がバイト完全一致で完走し EOF 切断する。
    let drainClient = try RawUnixSocketClient(path: server.socketPath)
    defer { drainClient.close() }
    var smallBuf: Int32 = 8192
    _ = setsockopt(
      drainClient.fd, SOL_SOCKET, SO_RCVBUF, &smallBuf, socklen_t(MemoryLayout<Int32>.size))
    try sendToolCall(drainClient, id: .int(1), name: "Skill", argsJSON: #"{"skill":"big"}"#)
    XCTAssertEqual(Darwin.shutdown(drainClient.fd, SHUT_WR), 0, "送信側を half-close する")
    pumpMain(until: { bigSent.get() && drainClient.hasReadableData() }, "大応答が送出開始される")
    let drained = try XCTUnwrap(try drainClient.readJSON(timeout: 10))
    XCTAssertEqual(firstText(drained), payload, "EAGAIN 分割送出で 384 KiB 応答に欠損・ズレがない")
    XCTAssertTrue(drainClient.waitForEOF(), "half-close 済み接続は大応答 drain 後に EOF で閉じる")

    // 2. 分割送出完了後（writeSource suspended 状態）の server.close() がクラッシュせず切断する。
    bigSent.set(false)
    let suspendedClient = try RawUnixSocketClient(path: server.socketPath)
    defer { suspendedClient.close() }
    _ = setsockopt(
      suspendedClient.fd, SOL_SOCKET, SO_RCVBUF, &smallBuf, socklen_t(MemoryLayout<Int32>.size))
    try sendToolCall(suspendedClient, id: .int(2), name: "Skill", argsJSON: #"{"skill":"big"}"#)
    pumpMain(until: { bigSent.get() && suspendedClient.hasReadableData() })
    XCTAssertEqual(firstText(try XCTUnwrap(try suspendedClient.readJSON(timeout: 10))), payload)
    try sendToolCall(suspendedClient, id: .int(3), name: "Skill", argsJSON: #"{"skill":"ping"}"#)
    XCTAssertEqual(firstText(try XCTUnwrap(try suspendedClient.readJSON())), "ok")
    server.close()
    XCTAssertTrue(suspendedClient.waitForEOF(), "suspended writeSource 状態でも安全に切断される")

    // 3. 未読滞留中（writeSource active 状態）の server.close() で安全終了し進行中呼び出しもキャンセルする。
    try assertActiveWriteSourceClosesSafelyAndCancelsInFlight(payload: payload)
  }

  private func assertActiveWriteSourceClosesSafelyAndCancelsInFlight(payload: String) throws {
    let bigSent = LockedBox(false)
    let gate = AsyncGate()
    let server = try HarnessMCPServer(
      exposure: HarnessTestSupport.makeRootExposure(skill: { input in
        if input.skill == "big" {
          bigSent.set(true)
          return payload
        }
        _ = await gate.wait()
        return "never"
      }),
      relayBinaryPath: HarnessTestSupport.orbeMcpPath
    )
    defer { server.close() }

    let client = try RawUnixSocketClient(path: server.socketPath)
    defer { client.close() }
    var smallBuf: Int32 = 8192
    _ = setsockopt(client.fd, SOL_SOCKET, SO_RCVBUF, &smallBuf, socklen_t(MemoryLayout<Int32>.size))
    try sendToolCall(client, id: .int(1), name: "Skill", argsJSON: #"{"skill":"big"}"#)
    try sendToolCall(client, id: .int(2), name: "Skill", argsJSON: #"{"skill":"hold"}"#)
    pumpMain(
      until: { bigSent.get() && gate.hasEntered && client.hasReadableData() },
      "active writeSource 滞留かつ進行中呼び出し待機に到達する")
    server.close()
    pumpMain(until: { gate.wasCancelled }, "active writeSource の close() で進行中呼び出しがキャンセルされる")
    XCTAssertTrue(client.waitForEOF(), "active writeSource 状態でも安全に切断される")
  }

  private struct RunningRelay {
    let proc: Process
    let outBox: LockedBox<Data?>
    let errBox: LockedBox<Data?>

    var isFinished: Bool { !proc.isRunning && outBox.get() != nil && errBox.get() != nil }

    func cancelIfRunning() {
      if proc.isRunning {
        proc.terminate()
        _ = waitUntil(2) { !proc.isRunning }
      }
    }

    func output() -> RelayOutput? {
      guard isFinished else { return nil }
      return RelayOutput(
        code: proc.terminationStatus,
        stdout: String(bytes: outBox.get() ?? Data(), encoding: .utf8) ?? "",
        stderr: String(bytes: errBox.get() ?? Data(), encoding: .utf8) ?? ""
      )
    }
  }

  private func startRelayHalfClose(socketPath: String, input: String) throws -> RunningRelay {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: HarnessTestSupport.orbeMcpPath)
    proc.arguments = ["--relay", socketPath]
    proc.environment = ["PATH": "/usr/bin:/bin"]
    let inPipe = Pipe()
    let outPipe = Pipe()
    let errPipe = Pipe()
    try inPipe.fileHandleForWriting.write(contentsOf: Data(input.utf8))
    try inPipe.fileHandleForWriting.close()
    proc.standardInput = inPipe
    proc.standardOutput = outPipe
    proc.standardError = errPipe
    try proc.run()
    let outBox = LockedBox<Data?>(nil)
    let errBox = LockedBox<Data?>(nil)
    DispatchQueue.global().async { outBox.set(outPipe.fileHandleForReading.readDataToEndOfFile()) }
    DispatchQueue.global().async { errBox.set(errPipe.fileHandleForReading.readDataToEndOfFile()) }
    return RunningRelay(proc: proc, outBox: outBox, errBox: errBox)
  }

  private func assertSocketDirectoryAllocationAndCleanup() throws {
    let base = TestScratch.root.path
    guard
      base.utf8.count <= HarnessSocketDirectory.maxSunPathBytes - "/oh-XXXXXX/s.sock".utf8.count
    else { return }
    let direct = try HarnessSocketDirectory.allocate(userTempDir: base, fallbackDir: "/unused")
    defer { HarnessSocketDirectory.cleanup(direct) }
    let directDir = try XCTUnwrap(direct.ownedDirectory)
    XCTAssertLessThanOrEqual(direct.socketPath.utf8.count, HarnessSocketDirectory.maxSunPathBytes)
    XCTAssertEqual(try posixMode(of: directDir), 0o700)
    try Data().write(to: URL(fileURLWithPath: direct.socketPath))
    XCTAssertTrue(FileManager.default.fileExists(atPath: direct.socketPath))
    HarnessSocketDirectory.cleanup(direct)
    XCTAssertFalse(FileManager.default.fileExists(atPath: direct.socketPath))
    XCTAssertFalse(FileManager.default.fileExists(atPath: directDir))

    let overUserTemp = "/" + String(repeating: "u", count: HarnessSocketDirectory.maxSunPathBytes)
    let fallback = try HarnessSocketDirectory.allocate(
      userTempDir: overUserTemp, fallbackDir: base)
    defer { HarnessSocketDirectory.cleanup(fallback) }
    let fbDir = try XCTUnwrap(fallback.ownedDirectory)
    XCTAssertTrue(fbDir.hasPrefix(base), "userTempDir 超過時は fallbackDir へフォールバックする")
    XCTAssertEqual(try posixMode(of: fbDir), 0o700)
    HarnessSocketDirectory.cleanup(fallback)
    XCTAssertFalse(FileManager.default.fileExists(atPath: fbDir))
  }

  private func posixMode(of path: String) throws -> mode_t {
    var st = stat()
    guard stat(path, &st) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .ENOENT) }
    return st.st_mode & 0o777
  }
}
