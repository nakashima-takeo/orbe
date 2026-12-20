import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 実行中ターンの自動引き継ぎと、承認ポリシー切替による同じ子の隔離が重なったときの終わり方を守る。
///
/// 壊れると何が起きるか: 自動引き継ぎは切替区間の終了を、切替側は隔離した子のループの終了を待ち合って止まり、
/// 会話内の全セッションが新しいターン・モデル切替・承認ポリシーの再切替を受け付けなくなる。
extension HarnessEngineTests {
  private typealias Support = HarnessEngineTestSupport

  /// 子のターンが上限に達して自動引き継ぎが切替区間の終了を待っている間に、その子が新しいポリシーに非対応で
  /// 隔離されても、引き継ぎを打ち切って子を隔離の理由で失敗させ、切替を終える。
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
    provider.registerRole(.init(identity: .init(name: "worker", source: .user), instructions: "w"))
    let hub = try openHub(
      Support.makeOptions(
        kind: .agy, approvalPolicy: .ask, launcher: { $0 == .agy ? rootCmd : childCmd },
        contextProvider: provider))
    defer {
      try? touchFlag(atPath: childGo)
      try? touchFlag(atPath: rootGateRelease)
      Support.shutdown(hub)
    }
    let world = HarnessFallbackWorld(chain: [Support.fake(.agy)])
    world.roleChains = ["worker": [Support.fake(.claude), Support.fake(.claude, "fake-large")]]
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
}
