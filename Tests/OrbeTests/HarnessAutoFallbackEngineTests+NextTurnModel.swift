import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAutoFallbackEngineTests {
  func testNextTurnModelIsAppliedBeforeTheQuotaOfTheOldModelIsJudged() throws {
    let (hub, world) = try startHub(chain: [Support.fake(.claude), Support.fake(.agy)])
    defer { Support.shutdown(hub) }
    let gate = TestScratch.caseDir.appendingPathComponent("finish-turn")
    hub.submitHuman("!await-file \(gate.path)")
    try selectNextTurnCodex(in: hub)
    world.exhaust(.claude)
    hub.submitHuman("!say 次のターン")
    try Data().write(to: gate)
    Support.waitForOutcomes(in: hub, atLeast: 2)

    XCTAssertEqual(Probe.handoffs(hub).map(\.toKind), [.codex])
    XCTAssertEqual(Probe.handoffs(hub).map(\.trigger), [.manual], "利用枠による自動切替ではない")
  }

  func testAutomaticSwitchDuringATurnKeepsADifferentSelectionAndReleasesTheSameOne() throws {
    for (fallback, switches) in [
      (HarnessAgentKind.agy, [HarnessAgentKind.agy, .codex]), (.codex, [.codex]),
    ] {
      let (hub, _) = try startHub(chain: [Support.fake(.claude), Support.fake(fallback)])
      defer { Support.shutdown(hub) }
      let gate = TestScratch.caseDir.appendingPathComponent("finish-\(fallback.rawValue)")
      hub.submitHuman(
        "!await-file \(gate.path)\n!prompt-error-on claude/fake-small -32003 {}\n!say 続き")
      try selectNextTurnCodex(in: hub)
      try Data().write(to: gate)
      Support.waitForOutcomes(in: hub, atLeast: 1)

      XCTAssertEqual(hub.rootSession.kind, fallback, "ターンの続きは優先順の候補が引き受ける")
      XCTAssertEqual(hub.nextTurnModel == nil, fallback == .codex)
      hub.submitHuman("!say 次のターン")
      Support.waitForOutcomes(in: hub, atLeast: 2)
      XCTAssertEqual(Probe.handoffs(hub).map(\.toKind), switches)
      XCTAssertNil(hub.nextTurnModel)
    }
  }

  private func selectNextTurnCodex(in hub: HarnessHub) throws {
    let result = try Support.awaitMain {
      await hub.handoffRoot(to: .codex, model: .explicit("fake-small"), origin: .manual)
    }
    XCTAssertEqual(result, .appliesNextTurn)
  }
}
