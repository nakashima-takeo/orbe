import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 承認ポリシー適用失敗子の隔離待機窓（`cancelGrace` 中）における退行境界を守る:
/// 1. 失敗子自身からの遅延許可要求・遅延 MCP ツール呼び出しが `acceptsTools == false` で遮断されること
/// 2. 失敗子配下の稼働中孫に対して同期封鎖で即座に `cancel`・`quiesceSubtree` が走り、
///    待機窓中の新規許可・遅延 MCP 遮断と `.outcome(.cancelled(.interrupt))` が `s2` 終了前に確定し、
///    孫完了による `s2.inbox` の `childDone` 汚染や親子同時失敗時の `.failed` / `childFailed` 非決定性が起きないこと
/// 3. 複数失敗子が同時発生したとき、1 体目が `cancelGrace` 待機に入っていても 2 体目が即座に同期封鎖されること
extension HarnessEngineTests {
  private typealias Support = HarnessEngineTestSupport

  /// 失敗子 `s2` の `cancelGrace` 待機窓中に届いた `s2` 自身の遅延許可／遅延 MCP ツールおよび
  /// 配下の稼働中孫 `s3` の既存問い合わせ閉鎖・新規許可／遅延 MCP ツール遮断・中断確定が同期封鎖で完結し、
  /// `s2` が `cancelGrace` 内に通常復帰すると `.outcome(.failed)` → `.released(exited: false)` の順で
  /// 確定して親へ `.childFailed` を配信する。
  func testIsolationGraceWindowBlocksFailedChildAndRunningGrandchildThenQuiesces() throws {
    let dir = TestScratch.caseDir
    let paths = GraceWindowPaths(
      childPermLog: dir.appendingPathComponent("gw-child-perm.log").path,
      childMcpLog: dir.appendingPathComponent("gw-child-mcp.log").path,
      grandPermLog: dir.appendingPathComponent("gw-grand-perm.log").path,
      grandMcpLog: dir.appendingPathComponent("gw-grand-mcp.log").path,
      grandReady: dir.appendingPathComponent("gw-grand-ready.flag").path,
      childInGrace: dir.appendingPathComponent("gw-child-grace.flag").path,
      childRelease: dir.appendingPathComponent("gw-child-go.flag").path,
      grandProbeDone: dir.appendingPathComponent("gw-grand-done.flag").path)

    let hub = try openGraceWindowHierarchyHub(paths: paths)
    defer {
      try? touchFlag(atPath: paths.childInGrace)
      try? touchFlag(atPath: paths.childRelease)
      Support.shutdown(hub)
    }

    // s3 は既存質問を積んだ稼働中（非許可待ち）状態で待機し、s2 の隔離待機窓中に新規許可・MCP を試す。
    // s2 は cancel 受信後に待機窓へ留まり、自身の遅延許可・MCP を試したうえで childRelease まで終了を待つ。
    let grandPrompt = [
      "ask:grand-existing-q",
      "signal-flag:\(paths.grandReady)",
      "wait-flag:\(paths.childInGrace)",
      "perm:late-grand-perm:allow_once",
      "ask:late-grand-q",
      "signal-flag:\(paths.grandProbeDone)",
      "wait-cancel",
    ].joined(separator: ";")
    let childPrompt = [
      "spawn:leaf:\(grandPrompt)",
      "wait-cancel",
      "perm:late-child-perm:allow_once",
      "ask:late-child-q",
      "signal-flag:\(paths.childInGrace)",
      "wait-flag:\(paths.childRelease)",
    ].joined(separator: "|")

    hub.submitHuman("spawn:mid:\(childPrompt)")
    pumpMain(
      until: {
        FileManager.default.fileExists(atPath: paths.grandReady) && hub.inquiries.count == 1
      },
      timeout: Support.timeout, "稼働中孫 s3 が既存質問を積んでターン中になる")

    var switchRes: HarnessSetApprovalPolicyResult?
    Task { @MainActor in switchRes = await hub.setApprovalPolicy(.never) }

    pumpMain(
      until: { FileManager.default.fileExists(atPath: paths.grandProbeDone) },
      timeout: Support.timeout, "失敗子 s2 の待機窓中に s2・孫 s3 双方の遅延プローブが完了する")
    XCTAssertNil(switchRes, "前提: 失敗子 s2 はまだ cancelGrace 待機窓に留まっている")
    XCTAssertTrue(
      try XCTUnwrap(hub.sessionSnapshot(id: "s2")).isConnected,
      "前提: 失敗子 s2 はまだ cancelGrace 待機窓に留まり接続解放前")
    assertGraceWindowBlockedInFlight(hub: hub, paths: paths)

    try touchFlag(atPath: paths.childRelease)
    pumpMain(until: { switchRes == .switched(.never) }, timeout: Support.timeout)
    assertGraceWindowChildFailedAndGrandchildInterrupted(hub: hub)
  }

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

  /// 失敗子 `s2` と配下の孫 `s3`（同時失敗）および `s4`（正常適用・`endTurn` 先行完了）が存在するとき、
  /// 最上位の失敗子 `s2` の同期封鎖で配下へ即座に `quiesceSubtree` と `cancel` が走り、`s2` の待機窓中に
  /// `s3` が `.failed` や `childFailed` にならず、`s4` が `.completed` や `childDone` で `s2.inbox` を汚染しない。
  func testSimultaneousParentChildFailureQuiescesGrandchildrenImmediatelyWithoutInboxPollution()
    throws
  {
    let dir = TestScratch.caseDir
    let paths = SubtreeQuiescePaths(
      s3Ready: dir.appendingPathComponent("pc-s3-ready.flag").path,
      s4Ready: dir.appendingPathComponent("pc-s4-ready.flag").path,
      s2InGrace: dir.appendingPathComponent("pc-s2-grace.flag").path,
      s2Release: dir.appendingPathComponent("pc-s2-release.flag").path,
      s3Cancelled: dir.appendingPathComponent("pc-s3-cancelled.flag").path,
      s4Finished: dir.appendingPathComponent("pc-s4-finished.flag").path)

    let hub = try openSubtreeQuiesceHub()
    defer {
      try? touchFlag(atPath: paths.s2InGrace)
      try? touchFlag(atPath: paths.s2Release)
      Support.shutdown(hub)
    }

    let s3Prompt = [
      "signal-flag:\(paths.s3Ready)", "wait-cancel", "signal-flag:\(paths.s3Cancelled)",
    ]
    .joined(separator: ";")
    let s4Prompt = [
      "signal-flag:\(paths.s4Ready)", "wait-flag:\(paths.s2InGrace)",
      "signal-flag:\(paths.s4Finished)",
    ].joined(separator: ";")
    let childPrompt = [
      "spawn:leaf-fail:\(s3Prompt)", "spawn:leaf-ok:\(s4Prompt)",
      "wait-cancel", "signal-flag:\(paths.s2InGrace)", "wait-flag:\(paths.s2Release)",
    ].joined(separator: "|")

    hub.submitHuman("spawn:mid:\(childPrompt)")
    pumpMain(
      until: {
        FileManager.default.fileExists(atPath: paths.s3Ready)
          && FileManager.default.fileExists(atPath: paths.s4Ready)
      },
      timeout: Support.timeout)

    var switchRes: HarnessSetApprovalPolicyResult?
    Task { @MainActor in switchRes = await hub.setApprovalPolicy(.never) }
    try assertGrandchildrenQuiescedDuringChildGrace(
      hub: hub, paths: paths, switchRes: { switchRes })

    try touchFlag(atPath: paths.s2Release)
    pumpMain(until: { switchRes == .switched(.never) }, timeout: Support.timeout)
    XCTAssertFalse(try XCTUnwrap(hub.sessionSnapshot(id: "s2")).isConnected)
    XCTAssertFalse(try XCTUnwrap(hub.sessionSnapshot(id: "s3")).isConnected)
  }

  // MARK: - Helpers

  private struct GraceWindowPaths {
    let childPermLog, childMcpLog, grandPermLog, grandMcpLog: String
    let grandReady, childInGrace, childRelease, grandProbeDone: String
  }

  private struct MultiFailPaths {
    let s2Ready, s2InGrace, s2Release, s3Ready, s3PermLog, s3McpLog, s3ProbeDone: String
  }

  private func openGraceWindowHierarchyHub(paths: GraceWindowPaths) throws -> HarnessHub {
    let rootCmd = try makeApprovalStubCommand(named: "gw_root", config: ApprovalStubConfig())
    let childCmd = try makeApprovalStubCommand(
      named: "gw_child",
      config: ApprovalStubConfig(
        modes: ["workspace-write", "agent", "agent-full-access"],
        initialMode: "workspace-write", rejectModes: ["agent-full-access"],
        permLogPath: paths.childPermLog, mcpLogPath: paths.childMcpLog))
    let grandCmd = try makeApprovalStubCommand(
      named: "gw_grand",
      config: ApprovalStubConfig(
        modes: ["default", "auto", "accept-edits"], initialMode: "default",
        permLogPath: paths.grandPermLog, mcpLogPath: paths.grandMcpLog))

    let provider = StubHarnessContextProvider()
    provider.registerRole(
      .init(
        identity: .init(name: "mid", source: .user), prompt: "m",
        allowedRoles: ["leaf"], assignment: .init(kind: .codex)))
    provider.registerRole(
      .init(
        identity: .init(name: "leaf", source: .user), prompt: "l", assignment: .init(kind: .agy)))
    return try openHub(
      Support.makeOptions(
        approvalPolicy: .ask,
        launcher: { $0 == .claude ? rootCmd : ($0 == .codex ? childCmd : grandCmd) },
        contextProvider: provider, cancelGrace: 5.0))
  }

  private func assertGraceWindowBlockedInFlight(hub: HarnessHub, paths: GraceWindowPaths) {
    // 境界 1: 失敗子 s2 自身の遅延許可・遅延 MCP ツールが待機窓中に遮断される。
    XCTAssertEqual(readLinesIfPresent(atPath: paths.childPermLog), ["late-child-perm:cancelled"])
    XCTAssertEqual(
      readLinesIfPresent(atPath: paths.childMcpLog), ["Agent:ok", "AskUserQuestion:error"])
    XCTAssertFalse(hasAutoApprovedEntry(in: hub, sessionId: "s2"))
    XCTAssertFalse(
      hub.entries(forSession: "s2").contains {
        if case .askUserAccepted = $0 { return true }
        return false
      })

    // 境界 2（待機窓中）: 同期 quiesceSubtree により孫 s3 の既存質問が閉鎖され遅延許可・MCP も遮断される。
    XCTAssertTrue(hub.inquiries.isEmpty, "孫の既存質問が同期閉鎖され失敗子・孫の遅延質問も登録されない")
    XCTAssertEqual(readLinesIfPresent(atPath: paths.grandPermLog), ["late-grand-perm:cancelled"])
    XCTAssertEqual(
      readLinesIfPresent(atPath: paths.grandMcpLog),
      ["AskUserQuestion:ok", "AskUserQuestion:error"])
    XCTAssertFalse(hasAutoApprovedEntry(in: hub, sessionId: "s3"))
  }

  private func assertGraceWindowChildFailedAndGrandchildInterrupted(hub: HarnessHub) {
    // 同期 quiesceSubtree により孫 s3 のターン中断が記録される。
    pumpMain(
      until: { self.hasInterruptedOutcome(in: hub, sessionId: "s3") }, timeout: Support.timeout)
    // cancelGrace 内通常復帰経路で .outcome(.failed(元の拒否理由)) → .released(exited: false) と親通知を保つ。
    let s2Entries = hub.entries(forSession: "s2")
    let failedIdx = s2Entries.firstIndex {
      if case .outcome(.failed(reason: let reason, waits: _)) = $0 {
        return reason.contains("rejected:agent-full-access")
      }
      return false
    }
    let releasedIdx = s2Entries.firstIndex {
      if case .released(exited: false) = $0 { return true }
      return false
    }
    XCTAssertNotNil(failedIdx, "cancelGrace 内通常復帰で元の拒否理由のまま .outcome(.failed) が確定する")
    XCTAssertNotNil(releasedIdx, "解放時に .released(exited: false) が記録される")
    if let failedIdx, let releasedIdx {
      XCTAssertLessThan(failedIdx, releasedIdx, "通常復帰隔離でも .outcome(.failed) が .released より先")
    }
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 2)
    XCTAssertTrue(
      Support.deliveredItems(in: hub, sessionId: "s1").flatMap { $0 }.contains {
        $0.kind == .childFailed && $0.summary.contains("s2")
      }, "通常復帰隔離後に親へ .childFailed が配信される")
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
        identity: .init(name: "fail-a", source: .user), prompt: "a",
        assignment: .init(kind: .claude)))
    provider.registerRole(
      .init(
        identity: .init(name: "fail-b", source: .user), prompt: "b", assignment: .init(kind: .codex)
      ))
    return try openHub(
      Support.makeOptions(
        kind: .agy, approvalPolicy: .ask,
        launcher: { $0 == .agy ? rootCmd : ($0 == .claude ? s2Cmd : s3Cmd) },
        contextProvider: provider, cancelGrace: 5.0))
  }

  private struct SubtreeQuiescePaths {
    let s3Ready, s4Ready, s2InGrace, s2Release, s3Cancelled, s4Finished: String
  }

  private func openSubtreeQuiesceHub() throws -> HarnessHub {
    let agyOk = try makeApprovalStubCommand(
      named: "pc_agy_ok",
      config: ApprovalStubConfig(
        modes: ["default", "auto", "accept-edits"], initialMode: "default"))
    let codexFail = try makeApprovalStubCommand(
      named: "pc_codex_fail",
      config: ApprovalStubConfig(
        modes: ["workspace-write", "agent", "agent-full-access"],
        initialMode: "workspace-write", rejectModes: ["agent-full-access"]))
    let claudeFail = try makeApprovalStubCommand(
      named: "pc_claude_fail",
      config: ApprovalStubConfig(rejectModes: ["bypassPermissions"]))
    let provider = StubHarnessContextProvider()
    provider.registerRole(
      .init(
        identity: .init(name: "mid", source: .user), prompt: "m",
        allowedRoles: ["leaf-fail", "leaf-ok"], assignment: .init(kind: .codex)))
    provider.registerRole(
      .init(
        identity: .init(name: "leaf-fail", source: .user), prompt: "f",
        assignment: .init(kind: .claude)))
    provider.registerRole(
      .init(
        identity: .init(name: "leaf-ok", source: .user), prompt: "o", assignment: .init(kind: .agy))
    )
    return try openHub(
      Support.makeOptions(
        kind: .agy, approvalPolicy: .ask,
        launcher: { $0 == .agy ? agyOk : ($0 == .codex ? codexFail : claudeFail) },
        contextProvider: provider, cancelGrace: 5.0))
  }

  private func assertGrandchildrenQuiescedDuringChildGrace(
    hub: HarnessHub, paths: SubtreeQuiescePaths, switchRes: () -> HarnessSetApprovalPolicyResult?
  ) throws {
    pumpMain(
      until: {
        FileManager.default.fileExists(atPath: paths.s3Cancelled)
          && FileManager.default.fileExists(atPath: paths.s4Finished)
          && self.hasInterruptedOutcome(in: hub, sessionId: "s3")
          && self.hasInterruptedOutcome(in: hub, sessionId: "s4")
      },
      timeout: Support.timeout, "s2 待機窓中に同期 quiesceSubtree により孫 s3・s4 が即座に中断確定する")
    XCTAssertNil(switchRes(), "前提: 親失敗子 s2 はまだ cancelGrace 待機窓に留まっている")
    XCTAssertTrue(try XCTUnwrap(hub.sessionSnapshot(id: "s2")).isConnected)
    for id in ["s3", "s4"] {
      XCTAssertFalse(
        hub.entries(forSession: id).contains {
          if case .outcome(.failed) = $0 { return true }
          if case .outcome(.completed) = $0 { return true }
          return false
        }, "孫 \(id) は .failed / .completed にならず .cancelled(.interrupt) で確定する")
    }
    XCTAssertTrue(
      try XCTUnwrap(hub.sessionById["s2"]).inbox.isEmpty,
      "待機窓中の孫終了で s2.inbox へ childDone / childFailed が汚染されない")
  }

  private func hasInterruptedOutcome(in hub: HarnessHub, sessionId: String) -> Bool {
    hub.entries(forSession: sessionId).contains {
      if case .outcome(.cancelled(cause: .interrupt)) = $0 { return true }
      return false
    }
  }
}
