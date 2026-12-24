import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 親ハンドオフが会話の承認ポリシーを新 CLI へ降格なしで適用し、適用できなければ切り替えないことを守る。
extension HarnessEngineTests {
  private typealias Support = HarnessEngineTestSupport

  /// 新 CLI が会話の承認ポリシー（`.ask`）に当たるモードを持たないとき、緩いモードで起動せず切替を拒否し、旧親を残す。
  func testParentHandoffRejectsWhenNewCLICannotApplyCurrentApprovalPolicy() throws {
    let looseOnly = try makeApprovalStubCommand(
      named: "handoff-loose-only",
      config: .init(modes: ["auto", "acceptEdits", "bypassPermissions"], initialMode: "auto"))
    let fake = Support.fakeLauncher()
    let launcher: HarnessAdapterLauncher = { kind in
      kind == .claude ? looseOnly : try await fake(kind)
    }
    let hub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(
          kind: .codex, approvalPolicy: .ask, launcher: launcher))
    }
    defer { Support.shutdown(hub) }
    hub.submitHuman("!say 実体化")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    let entriesBefore = hub.entries(forSession: "s1")

    let result = try Support.awaitMain { await hub.handoffRoot(to: .claude) }

    guard case .rejected = result else { return XCTFail("切り替えずに拒否する: \(result)") }
    XCTAssertEqual(hub.rootSession.kind, .codex)
    XCTAssertEqual(hub.approvalPolicy, .ask)
    XCTAssertEqual(hub.entries(forSession: "s1"), entriesBefore, "境界ログも新親の記録も積まない")
  }
}
