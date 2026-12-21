import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `codex`/`agy` 進行中ターン途中の承認ポリシー切替が次ターンから効く状態（#34 実行層）を守る。
///
/// 壊れると何が起きるか: 切替が今のターンに効いたと誤表示する、旧ターンが終わっても「次ターンから適用」が消えない。
extension HarnessEngineTests {
  private typealias Support = HarnessEngineTestSupport

  /// `codex`/`agy` の進行中ターン途中切替で `hasRunningNextTurnApprovalSession`・
  /// `hasUnappliedStrictApprovalDowngrade`・`appliesOnNextTurn` が立ち、旧ターン完了・中断で自動解除され、
  /// `claude` 単独および隔離対象のみの `codex` 子では立たないことを検証する。
  func testNextTurnApprovalStateAndHistoryForCodexAndAgyClearsOnTurnEndAndInterrupt() throws {
    try verifyCodexNextTurnStateClearsOnTurnCompletion()
    try verifyAgyNextTurnStateClearsOnInterrupt()
    try verifyClaudeAndIsolatedCodexDoNotSetAppliesOnNextTurn()
  }

  private func verifyCodexNextTurnStateClearsOnTurnCompletion() throws {
    let dir = TestScratch.caseDir
    let readyFlag = dir.appendingPathComponent("nt-codex-ready.flag").path
    let doneFlag = dir.appendingPathComponent("nt-codex-done.flag").path
    let cmd = try makeApprovalStubCommand(
      named: "nt_codex",
      config: ApprovalStubConfig(
        modes: ["workspace-write", "agent", "agent-full-access"],
        initialMode: "workspace-write"))
    let hub = try openHub(
      Support.makeOptions(kind: .codex, approvalPolicy: .never, launcher: { _ in cmd }))
    defer {
      try? touchFlag(atPath: doneFlag)
      Support.shutdown(hub)
    }

    hub.submitHuman("signal-flag:\(readyFlag)\nwait-flag:\(doneFlag)")
    pumpMain(until: { FileManager.default.fileExists(atPath: readyFlag) }, timeout: Support.timeout)
    XCTAssertTrue(hub.hasRunningNextTurnApprovalSession)
    XCTAssertFalse(hub.hasUnappliedStrictApprovalDowngrade)

    XCTAssertEqual(try Support.awaitMain { await hub.setApprovalPolicy(.ask) }, .switched(.ask))
    XCTAssertTrue(hub.hasRunningNextTurnApprovalSession)
    XCTAssertTrue(hub.hasUnappliedStrictApprovalDowngrade)
    XCTAssertTrue(
      hub.entries(forSession: "s1").contains {
        if case .approvalPolicy(let e) = $0 {
          return e.result == .switched && e.policy == .ask && e.appliesOnNextTurn
        }
        return false
      })

    try touchFlag(atPath: doneFlag)
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertFalse(hub.hasRunningNextTurnApprovalSession)
    XCTAssertFalse(hub.hasUnappliedStrictApprovalDowngrade, "旧ターン完了で未反映警告が自動解除される")
  }

  private func verifyAgyNextTurnStateClearsOnInterrupt() throws {
    let readyFlag = TestScratch.caseDir.appendingPathComponent("nt-agy-ready.flag").path
    let agyConfig = ApprovalStubConfig(
      modes: ["default", "auto", "accept-edits"], initialMode: "default")
    let cmd = try makeApprovalStubCommand(named: "nt_agy", config: agyConfig)
    let hub = try openHub(
      Support.makeOptions(kind: .agy, approvalPolicy: .never, launcher: { _ in cmd }))
    defer { Support.shutdown(hub) }
    hub.submitHuman("signal-flag:\(readyFlag)\nwait-cancel")
    pumpMain(until: { FileManager.default.fileExists(atPath: readyFlag) }, timeout: Support.timeout)
    XCTAssertTrue(hub.hasRunningNextTurnApprovalSession)
    XCTAssertEqual(try Support.awaitMain { await hub.setApprovalPolicy(.ask) }, .switched(.ask))
    XCTAssertFalse(hub.hasUnappliedStrictApprovalDowngrade)
    XCTAssertTrue(
      hub.entries(forSession: "s1").contains {
        if case .approvalPolicy(let e) = $0 { return e.result == .switched && e.appliesOnNextTurn }
        return false
      })
    _ = hub.interrupt()
    XCTAssertFalse(hub.hasRunningNextTurnApprovalSession)
    Support.waitForOutcomes(in: hub, atLeast: 1)
  }

  private func verifyClaudeAndIsolatedCodexDoNotSetAppliesOnNextTurn() throws {
    let readyFlag = TestScratch.caseDir.appendingPathComponent("nt-claude-ready.flag").path
    let doneFlag = TestScratch.caseDir.appendingPathComponent("nt-claude-done.flag").path
    let claudeCmd = try makeApprovalStubCommand(named: "nt_claude", config: ApprovalStubConfig())
    let codexFailCmd = try makeApprovalStubCommand(
      named: "nt_codex_iso",
      config: ApprovalStubConfig(
        modes: ["workspace-write", "agent", "agent-full-access"],
        initialMode: "workspace-write", rejectModes: ["workspace-write"]))
    let provider = StubHarnessContextProvider()
    provider.registerRole(
      .init(
        identity: .init(name: "iso-codex", source: .user), instructions: "c"))

    let hub = try openHub(
      Support.makeOptions(
        kind: .claude, approvalPolicy: .never,
        launcher: { $0 == .claude ? claudeCmd : codexFailCmd }, contextProvider: provider))
    defer {
      try? touchFlag(atPath: doneFlag)
      Support.shutdown(hub)
    }

    Support.assignRoles(hub, ["iso-codex": Support.fake(.codex)])

    hub.submitHuman("spawn:iso-codex:signal-flag:\(readyFlag)|wait-cancel\nwait-flag:\(doneFlag)")
    pumpMain(until: { FileManager.default.fileExists(atPath: readyFlag) }, timeout: Support.timeout)

    // codex 子は .ask 適用失敗で隔離対象となり除外されるため、appliesOnNextTurn == false。
    XCTAssertEqual(try Support.awaitMain { await hub.setApprovalPolicy(.ask) }, .switched(.ask))
    XCTAssertFalse(hub.hasRunningNextTurnApprovalSession)
    XCTAssertFalse(hub.hasUnappliedStrictApprovalDowngrade)
    let switched: [HarnessApprovalPolicyEntry] = hub.entries(forSession: "s1").compactMap {
      if case .approvalPolicy(let e) = $0, e.result == .switched { return e }
      return nil
    }
    XCTAssertEqual(switched.last?.appliesOnNextTurn, false)
  }
}
