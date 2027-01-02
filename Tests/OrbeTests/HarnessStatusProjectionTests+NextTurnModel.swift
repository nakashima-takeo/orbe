import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessStatusProjectionTests {
  private typealias Support = HarnessEngineTestSupport

  func testFailedNextTurnSwitchNotifiesTheFailureInsteadOfThePreviousResponse() throws {
    for (sendsNow, expected) in [
      (false, "codex に接続できませんでした。発言は送信していません。"),
      (true, "codex に接続できませんでした。作業は途中で止まり、発言は送信していません。"),
    ] {
      XCTAssertEqual(try notifications(sendingNow: sendsNow), [expected])
    }
  }

  private func notifications(sendingNow sendsNow: Bool) throws -> [String?] {
    let launcher = Support.fakeLauncher(
      argsByKind: [.codex: ["--exit-code", "3"]], defaultArgs: ["--steering"])
    let hub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions(kind: .claude, launcher: launcher))
    }
    defer { Support.shutdown(hub) }
    let body = HarnessTabBody(
      conversationId: try XCTUnwrap(UUID(uuidString: hub.conversationId)),
      cwd: TestScratch.caseDir.path, binding: .fresh())
    defer { body.detachForClose() }
    body.attachHub(hub)
    let gate = TestScratch.caseDir.appendingPathComponent("finish-turn-\(sendsNow)")
    Support.startSteerableTurn("!say 前の応答\n!await-file \(gate.path)", in: hub)
    _ = try Support.awaitMain { await hub.handoffRoot(to: .codex) }
    hub.submitHuman("次の発言")
    if sendsNow { try Support.sendNow("次の発言", in: hub) }
    var notified: [String?] = []
    body.onEvent = { [unowned body] event in
      guard case .needsAttention = event, let status = body.projectedStatus,
        status.state == "done"
      else { return }
      notified.append(status.message?.resolve(with: LocalizationStore(language: .ja)))
    }

    try Data().write(to: gate)
    pumpMain(
      until: { !notified.isEmpty && hub.rootSession.turn == nil }, timeout: Support.timeout,
      "失敗の通知")
    return notified
  }
}
