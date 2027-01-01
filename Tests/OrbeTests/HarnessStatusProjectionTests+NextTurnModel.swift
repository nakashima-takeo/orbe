import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessStatusProjectionTests {
  private typealias Support = HarnessEngineTestSupport

  func testFailedNextTurnSwitchNotifiesTheFailureInsteadOfThePreviousResponse() throws {
    let launcher = Support.fakeLauncher(
      argsByKind: [.claude: ["--reject-model", "fake-large"], .codex: ["--exit-code", "3"]])
    let question: [String: Any] = [
      "question": "続けますか", "header": "確認", "multiSelect": false,
      "options": [["label": "はい", "description": "続行"]],
    ]
    let ask = try Support.toolLine("AskUserQuestion", ["questions": [question]])
    for (changesCLI, expected) in [
      (true, "codex に接続できませんでした。発言は送信していません。"),
      (false, "fake-large に切り替えられませんでした。続けるには発言を送信してください。"),
    ] {
      let hub = try Support.awaitMain {
        try await HarnessHub.start(Support.makeOptions(kind: .claude, launcher: launcher))
      }
      defer { Support.shutdown(hub) }
      let body = HarnessTabBody(
        conversationId: try XCTUnwrap(UUID(uuidString: hub.conversationId)),
        cwd: TestScratch.caseDir.path, binding: .fresh())
      defer { body.detachForClose() }
      let gate = TestScratch.caseDir.appendingPathComponent("finish-\(changesCLI)")
      body.attachHub(hub)
      hub.submitHuman(
        (changesCLI ? "" : ask + "\n") + "!say 前の応答\n!await-file \(gate.path)")
      pumpMain(
        until: {
          hub.pendingEntries(forSession: "s1").contains {
            if case .message(let text) = $0 { text.hasSuffix("前の応答") } else { false }
          }
        },
        timeout: Support.timeout, "ターンの開始")
      if changesCLI {
        _ = try Support.awaitMain { await hub.handoffRoot(to: .codex) }
        hub.submitHuman("次の発言")
      } else {
        _ = try Support.awaitMain { await hub.setModel("fake-large", origin: .manual) }
      }
      var notified: [String?] = []
      body.onEvent = { [unowned body] event in
        guard case .needsAttention = event, let status = body.projectedStatus,
          status.state == "done"
        else { return }
        notified.append(status.message?.resolve(with: LocalizationStore(language: .ja)))
      }
      try Data().write(to: gate)
      Support.waitForOutcomes(in: hub, atLeast: 1)
      if !changesCLI {
        let pending = try XCTUnwrap(hub.inquiries.first)
        try hub.answer(inquiryId: pending.id, with: .question(answers: ["はい"]))
      }
      pumpMain(until: { !notified.isEmpty }, timeout: Support.timeout, "失敗の通知")

      XCTAssertEqual(notified, [expected])
    }
  }
}
