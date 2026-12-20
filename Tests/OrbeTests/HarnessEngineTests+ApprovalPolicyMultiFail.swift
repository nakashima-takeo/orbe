import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 承認ポリシー適用に複数の子が同時に失敗したとき、1 体目の隔離待機窓の最中でも 2 体目を同期封鎖する境界を守る。
///
/// 壊れると何が起きるか: 2 体目の失敗子が 1 体目の待機完了まで許可要求や MCP ツールを通してしまう。
extension HarnessEngineTests {
  private typealias Support = HarnessEngineTestSupport

  /// 2 体の失敗子（`s2`・`s3`）が同時に隔離対象となったとき、1 体目 `s2` が `cancel` 受信後の
  /// 待機窓に留まっている最中に 2 体目 `s3` が同期封鎖され、既存問い合わせ閉鎖・`cancel` 到達・
  /// 遅延許可と遅延 MCP ツール遮断が 1 体目の待機完了前に完結する。
  func testMultipleFailedChildrenAreSealedSynchronouslyBeforeFirstCancelGraceEnds() throws {
    let dir = TestScratch.caseDir
    let paths = MultiFailPaths(
      s2Ready: dir.appendingPathComponent("mf-s2-ready.flag").path,
      s2InGrace: dir.appendingPathComponent("mf-s2-grace.flag").path,
      s2Release: dir.appendingPathComponent("mf-s2-go.flag").path,
      s3Ready: dir.appendingPathComponent("mf-s3-ready.flag").path,
      s3PermLog: dir.appendingPathComponent("mf-s3-perm.log").path,
      s3McpLog: dir.appendingPathComponent("mf-s3-mcp.log").path,
      s3ProbeDone: dir.appendingPathComponent("mf-s3-done.flag").path)

    let hub = try openMultiFailedChildrenHub(paths: paths)
    defer {
      try? touchFlag(atPath: paths.s2InGrace)
      try? touchFlag(atPath: paths.s2Release)
      Support.shutdown(hub)
    }

    let s2Prompt = [
      "signal-flag:\(paths.s2Ready)",
      "wait-cancel",
      "signal-flag:\(paths.s2InGrace)",
      "wait-flag:\(paths.s2Release)",
    ].joined(separator: "|")
    let s3Prompt = [
      "ask:s3-existing-q",
      "signal-flag:\(paths.s3Ready)",
      "wait-flag:\(paths.s2InGrace)",
      "perm:s3-late-perm:allow_once",
      "ask:s3-late-q",
      "wait-cancel",
      "signal-flag:\(paths.s3ProbeDone)",
    ].joined(separator: "|")

    hub.submitHuman("spawn:fail-a:\(s2Prompt)\nspawn:fail-b:\(s3Prompt)")
    pumpMain(
      until: {
        FileManager.default.fileExists(atPath: paths.s2Ready)
          && FileManager.default.fileExists(atPath: paths.s3Ready)
          && hub.inquiries.count == 1
      },
      timeout: Support.timeout, "失敗子 s2・s3 の双方が進行中ターンに入り s3 が既存質問を積む")

    var switchRes: HarnessSetApprovalPolicyResult?
    Task { @MainActor in switchRes = await hub.setApprovalPolicy(.never) }

    // 1 体目 s2 が待機窓にいる最中（s2Release 未解放）に 2 体目 s3 の同期封鎖・cancel・遅延遮断が完了する。
    pumpMain(
      until: { FileManager.default.fileExists(atPath: paths.s3ProbeDone) },
      timeout: Support.timeout, "1 体目の待機窓中に 2 体目の遅延プローブと cancel 受信が完了する")
    XCTAssertNil(switchRes, "前提: 1 体目 s2 はまだ cancelGrace 待機窓に留まっている")
    XCTAssertTrue(
      try XCTUnwrap(hub.sessionSnapshot(id: "s2")).isConnected,
      "1 体目 s2 が切断される前に 2 体目 s3 へ同期封鎖と cancel が届いている")
    XCTAssertTrue(hub.inquiries.isEmpty, "2 体目の既存問い合わせが同期閉鎖され遅延質問も登録されない")
    XCTAssertEqual(readLinesIfPresent(atPath: paths.s3PermLog), ["s3-late-perm:cancelled"])
    XCTAssertEqual(
      readLinesIfPresent(atPath: paths.s3McpLog), ["AskUserQuestion:ok", "AskUserQuestion:error"])

    try touchFlag(atPath: paths.s2Release)
    pumpMain(until: { switchRes == .switched(.never) }, timeout: Support.timeout)
    XCTAssertFalse(try XCTUnwrap(hub.sessionSnapshot(id: "s2")).isConnected)
    XCTAssertFalse(try XCTUnwrap(hub.sessionSnapshot(id: "s3")).isConnected)
    XCTAssertFalse(hasAutoApprovedEntry(in: hub, sessionId: "s3"))
  }

  private struct MultiFailPaths {
    let s2Ready, s2InGrace, s2Release, s3Ready, s3PermLog, s3McpLog, s3ProbeDone: String
  }

  private func openMultiFailedChildrenHub(paths: MultiFailPaths) throws -> HarnessHub {
    let rootCmd = try makeApprovalStubCommand(
      named: "mf_root",
      config: ApprovalStubConfig(
        modes: ["default", "auto", "accept-edits"], initialMode: "default"))
    let s2Cmd = try makeApprovalStubCommand(
      named: "mf_s2",
      config: ApprovalStubConfig(
        modes: ["default", "auto", "bypassPermissions"], initialMode: "default",
        rejectModes: ["bypassPermissions"]))
    let s3Cmd = try makeApprovalStubCommand(
      named: "mf_s3",
      config: ApprovalStubConfig(
        modes: ["workspace-write", "agent", "agent-full-access"],
        initialMode: "workspace-write", rejectModes: ["agent-full-access"],
        permLogPath: paths.s3PermLog, mcpLogPath: paths.s3McpLog))

    let provider = StubHarnessContextProvider()
    provider.registerRole(
      .init(
        identity: .init(name: "fail-a", source: .user), instructions: "a"))
    provider.registerRole(
      .init(
        identity: .init(name: "fail-b", source: .user), instructions: "b"
      ))
    let hub = try openHub(
      Support.makeOptions(
        kind: .agy, approvalPolicy: .ask,
        launcher: { $0 == .agy ? rootCmd : ($0 == .claude ? s2Cmd : s3Cmd) },
        contextProvider: provider, cancelGrace: 5.0))
    Support.assignRoles(hub, ["fail-a": Support.fake(.claude), "fail-b": Support.fake(.codex)])
    return hub
  }
}
