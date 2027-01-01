import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessComposerAndInterruptTests {
  func testCLICommandsFollowTheSelectedCLIOnceTheTurnEnds() throws {
    let gate = TestScratch.caseDir.appendingPathComponent("finish-turn")
    let live = try makeLiveStream(
      actions: HarnessStreamActions(loadCLICommands: { kind, _ in
        [HarnessACPAvailableCommand(name: "saved-\(kind.rawValue)", description: "")]
      }),
      launcher: Support.fakeLauncher(
        defaultArgs: ["--commands-json", #"[{"name":"connected","description":""}]"#]))
    let (hub, composer) = (live.hub, live.stream.composer)
    defer {
      live.stream.cancelBackgroundWork()
      live.body.detachForClose()
      Support.shutdown(hub)
    }
    live.stream.focusCoordinator.setSimulatedFocus(.composer)
    hub.submitHuman("!await-file \(gate.path)")
    pumpMain(until: { hub.rootSession.turn != nil }, timeout: Support.timeout, "ターンの開始")
    _ = try Support.awaitMain { await hub.handoffRoot(to: .codex) }
    composer.updateDraftFromUser("/")
    pumpMain(
      until: { composer.slashCandidates.map(\.name) == ["model", "connected"] },
      timeout: Support.timeout, "ターンの進行中は、実行中の CLI のコマンドを出す")

    try Data().write(to: gate)
    Support.waitForOutcomes(in: hub, atLeast: 1)
    pumpMain(
      until: { composer.slashCandidates.map(\.name) == ["model", "saved-codex"] },
      timeout: Support.timeout, "ターンが終わると、開いたままの候補も切替先の CLI のコマンドになる")

    _ = try Support.awaitMain { await hub.setModel("fake-small", origin: .manual) }
    XCTAssertNil(hub.nextTurnModel)
    XCTAssertEqual(composer.slashCandidates.map(\.name), ["model", "connected"])
  }
}
