import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessStatusProjectionTests {
  private typealias Support = HarnessEngineTestSupport

  func testFailedNextTurnSwitchNotifiesTheFailureInsteadOfThePreviousResponse() throws {
    let launcher = Support.fakeLauncher(argsByKind: [.codex: ["--exit-code", "3"]])
    let hub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions(kind: .claude, launcher: launcher))
    }
    defer { Support.shutdown(hub) }
    let body = HarnessTabBody(
      conversationId: try XCTUnwrap(UUID(uuidString: hub.conversationId)),
      cwd: TestScratch.caseDir.path, binding: .fresh())
    defer { body.detachForClose() }
    body.attachHub(hub)
    let gate = TestScratch.caseDir.appendingPathComponent("finish-turn")
    hub.submitHuman("!say 前の応答\n!await-file \(gate.path)")
    pumpMain(until: { hub.rootSession.turn != nil }, timeout: Support.timeout, "ターンの開始")
    _ = try Support.awaitMain { await hub.handoffRoot(to: .codex) }
    hub.submitHuman("次の発言")
    var notified: [String?] = []
    body.onEvent = { [unowned body] event in
      guard case .needsAttention = event, let status = body.projectedStatus,
        status.state == "done"
      else { return }
      notified.append(status.message?.resolve(with: LocalizationStore(language: .ja)))
    }

    try Data().write(to: gate)
    pumpMain(until: { !notified.isEmpty }, timeout: Support.timeout, "失敗の通知")

    XCTAssertEqual(notified, ["codex に接続できませんでした。発言は送信していません。"])
  }
}
