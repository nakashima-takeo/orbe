import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 停止処理中（`await conn.close()` 待機中）の `closingConnection` / `closingMCPServer` 退避と
/// `forceImmediateShutdownForExit()` による MCP ソケット即時閉鎖を守る。
extension HarnessEngineTests {
  private typealias Support = HarnessEngineTestSupport

  /// `beginShutdown` で `closeConnection` 待機中の `.stopping` ハブ（`connection`/`mcpServer` は `nil`）に対し、
  /// `forceImmediateShutdownForExit()` が退避 `closingMCPServer` を即時閉鎖・削除する。
  func testForceImmediateShutdownDuringClosingConnectionRemovesMCPSocket() throws {
    let dir = TestScratch.caseDir
    let termFlag = dir.appendingPathComponent("closing-term").path
    let allow = dir.appendingPathComponent("closing-allow").path
    let pidPath = dir.appendingPathComponent("closing.pid").path
    let mcpSockRecord = dir.appendingPathComponent("closing-mcp.sock.path").path

    let script = try Self.makeTimedGatedACPScript(
      named: "closing_gate.py", termFlag: termFlag, allowExit: allow,
      pidFile: pidPath, mcpSocketRecord: mcpSockRecord)
    let longKill = HarnessProcess.Timing(killGrace: 30, drainGrace: 0.2, exitWaitGrace: 1)

    let registry = HarnessHubRegistry()
    defer { Support.shutdownAll(registry) }
    defer { FileManager.default.createFile(atPath: allow, contents: Data()) }

    let hub = try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(
          launcher: { _ in
            .init(executable: script, arguments: [], environment: ["PATH": "/usr/bin:/bin"])
          },
          processTiming: longKill))
    }
    let childPid = try HarnessTestSupport.waitForPid(atPath: pidPath)
    defer { _ = kill(childPid, SIGKILL) }

    pumpMain(until: { FileManager.default.fileExists(atPath: mcpSockRecord) }, "MCP ソケット記録")
    let mcpSocketPath = try String(contentsOfFile: mcpSockRecord, encoding: .utf8)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    XCTAssertTrue(FileManager.default.fileExists(atPath: mcpSocketPath), "前提: MCP ソケット存在")

    let waitTask = try XCTUnwrap(registry.beginShutdown(conversationId: hub.conversationId))
    pumpMain(
      until: { FileManager.default.fileExists(atPath: termFlag) },
      "beginShutdown の停止処理が子プロセスへ SIGTERM を届ける")
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: mcpSocketPath),
      "前提: 子プロセス回収前は MCP ソケットが残っている")

    registry.forceImmediateShutdownForExit()
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: mcpSocketPath),
      "退避中の closingMCPServer が即時閉鎖・削除される")

    FileManager.default.createFile(atPath: allow, contents: Data())
    Support.awaitMainVoid { await waitTask.value }
    XCTAssertTrue(HarnessTestSupport.waitForProcessExit(childPid))
  }
}
