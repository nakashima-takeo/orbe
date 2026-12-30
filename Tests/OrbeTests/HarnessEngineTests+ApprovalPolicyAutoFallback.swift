import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessEngineTests {
  private typealias Support = HarnessEngineTestSupport

  func testApprovalIsolationOfChildWaitingForAutoFallbackDoesNotDeadlock() throws {
    let dir = TestScratch.caseDir
    let childReady = dir.appendingPathComponent("af-child-ready.flag").path
    let childGo = dir.appendingPathComponent("af-child-go.flag").path
    let rootGateEntered = dir.appendingPathComponent("af-root-gate.flag").path
    let rootGateRelease = dir.appendingPathComponent("af-root-release.flag").path
    let rootCmd = try makeApprovalStubCommand(
      named: "af_root",
      config: ApprovalStubConfig(
        modes: ["default", "auto", "accept-edits"], initialMode: "default", gateMode: "auto",
        gateEnteredPath: rootGateEntered, gateReleasePath: rootGateRelease))
    let childCmd = try makeApprovalStubCommand(
      named: "af_child",
      config: ApprovalStubConfig(modes: ["default", "auto", "acceptEdits"], initialMode: "default"))
    let provider = StubHarnessContextProvider()
    provider.registerAgent(.init(identity: .init(name: "worker", source: .user), instructions: "w"))
    let hub = try openHub(
      Support.makeOptions(
        kind: .agy, approvalPolicy: .ask, launcher: { $0 == .agy ? rootCmd : childCmd },
        contextProvider: provider))
    defer {
      try? touchFlag(atPath: childGo)
      try? touchFlag(atPath: rootGateRelease)
      Support.shutdown(hub)
    }
    let world = HarnessFallbackWorld(
      chain: [Support.fake(.claude), Support.fake(.claude, "fake-large")])
    world.install(on: hub)

    hub.submitHuman("spawn:worker:signal-flag:\(childReady)|wait-flag:\(childGo)|quota-error")
    pumpMain(
      until: { FileManager.default.fileExists(atPath: childReady) }, timeout: Support.timeout,
      "子のターンが始まる")
    var switchResult: HarnessSetApprovalPolicyResult?
    Task { @MainActor in switchResult = await hub.setApprovalPolicy(.never) }
    pumpMain(
      until: { FileManager.default.fileExists(atPath: rootGateEntered) }, timeout: Support.timeout,
      "承認ポリシーの切替区間に入る")
    try touchFlag(atPath: childGo)
    pumpMain(
      until: { hub.approvalPolicySwitchWaiters.count == 1 }, timeout: Support.timeout,
      "上限に達した子の自動引き継ぎが切替区間の終了を待つ")

    try touchFlag(atPath: rootGateRelease)
    pumpMain(until: { switchResult != nil }, timeout: Support.timeout, "切替が終わる")

    XCTAssertEqual(switchResult, .switched(.never))
    let childOutcomes = HarnessAutoFallbackProbe.outcomes(hub, "s2")
    guard case .failed(let reason, _, nil) = childOutcomes.last else {
      return XCTFail("子は隔離の理由で失敗する: \(childOutcomes)")
    }
    XCTAssertTrue(reason.contains("承認ポリシー"), reason)
    XCTAssertTrue(HarnessAutoFallbackProbe.modelSwitches(hub, "s2").isEmpty, "隔離した子は切り替えない")
    XCTAssertFalse(try XCTUnwrap(hub.sessionSnapshot(id: "s2")).isConnected)
  }

  func testRecoveryWaitsForEarlierApprovalSwitchAndReevaluatesPriority() throws {
    let entered = TestScratch.caseDir.appendingPathComponent("mode.in").path
    let release = TestScratch.caseDir.appendingPathComponent("mode.go").path
    let root = try makeApprovalStubCommand(
      named: "recovery",
      config: ApprovalStubConfig(
        modes: ["workspace-write", "agent-full-access"], initialMode: "workspace-write",
        gateMode: "agent-full-access", gateEnteredPath: entered, gateReleasePath: release))
    var attempts: [HarnessAgentKind] = []
    let hub = try openHub(
      Support.makeOptions(
        kind: .codex, model: "fake-small", approvalPolicy: .ask,
        launcher: { kind in
          if kind == .codex { return root }
          attempts.append(kind)
          return try await Support.fakeLauncher()(kind)
        }))
    let world = HarnessFallbackWorld(
      chain: [Support.fake(.agy), Support.fake(.claude)])
    defer {
      world.releaseRefresh()
      try? touchFlag(atPath: release)
      Support.shutdown(hub)
    }
    world.install(on: hub)
    for kind in HarnessAgentKind.allCases { world.exhaust(kind) }
    hub.submitHuman("再開")
    pumpMain(until: { hub.rootSession.recoveryWait != nil }, "親の回復待ち")
    world.holdsRefresh = true
    world.fireLatestTimer()
    pumpMain(until: { world.isRefreshHeld }, "定期確認での利用枠の取得")
    var result: HarnessSetApprovalPolicyResult?
    Task { @MainActor in result = await hub.setApprovalPolicy(.never) }
    pumpMain(until: { FileManager.default.fileExists(atPath: entered) }, "承認切替の開始")
    world.recover(.agy)
    world.releaseRefresh()
    pumpMain(until: { !hub.approvalPolicySwitchWaiters.isEmpty }, "承認切替の完了待ち")
    XCTAssertTrue(attempts.isEmpty)
    world.exhaust(.agy)
    world.recover(.claude)
    try touchFlag(atPath: release)
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertEqual(result, .switched(.never))
    XCTAssertEqual(attempts, [.claude])
    XCTAssertEqual(hub.rootSession.connection?.confirmedApprovalMode, "bypassPermissions")
  }
}
