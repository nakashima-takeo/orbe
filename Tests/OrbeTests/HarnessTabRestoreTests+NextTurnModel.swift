import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessTabRestoreTests {
  func testInputsReturnedByAFailedNextTurnSwitchAreNotSentAgainAfterReopening() throws {
    let folder = try makeDir("failed-switch")
    let conversation = seededConversation(in: folder)
    let working = Support.fakeLauncher(defaultArgs: ["--steering"])
    let before = try openSaved(conversation, in: folder) { kind in
      guard kind != .codex else { throw HarnessHubError.invalidConversationId("launcher") }
      return try await working(kind)
    }
    let gate = TestScratch.caseDir.appendingPathComponent("finish-turn").path
    Support.startSteerableTurn("!await-file \(gate)", in: before.hub)
    try selectNextTurnCodex(in: before.hub)
    before.hub.submitHuman("!say Mac から")
    XCTAssertTrue(before.hub.queueHuman("!say デバイスから", id: UUID()))
    XCTAssertEqual(before.saved, ["!say Mac から", "!say デバイスから"])

    XCTAssertTrue(FileManager.default.createFile(atPath: gate, contents: nil))
    pumpMain(
      until: { before.hub.nextTurnModel?.failureText != nil }, timeout: Support.timeout, "切替の失敗")
    let returned = "!say Mac から\n!say デバイスから"
    XCTAssertEqual(try stream(of: before).composer.draft, returned)
    XCTAssertEqual(before.saved, [])
    before.quit()

    let after = try openSaved(conversation, in: folder)
    XCTAssertEqual(after.body.queuedInputs, [])
    XCTAssertEqual(try stream(of: after).composer.draft, returned)
    try stream(of: after).submitComposer()
    Support.waitForOutcomes(in: after.hub, atLeast: 2)
    XCTAssertEqual(after.hub.rootSession.kind, .codex)
    XCTAssertEqual(after.delivered.dropFirst(), [[returned]])
  }

  func testRestoredInputsSentDuringTheSwitchReachTheNextTurnModelOnce() throws {
    let folder = try makeDir("restored-switch")
    let conversation = seededConversation(in: folder)
    let (sent, added, waiting) = ("!say 送る", "!say 切替中に送る", "!say 待つ")
    let before = try openSaved(conversation, in: folder)
    Support.startSteerableTurn("!hang", in: before.hub)
    try selectNextTurnCodex(in: before.hub)
    for text in [sent, added, waiting] { before.hub.submitHuman(text) }
    before.quit()

    let gate = TestScratch.caseDir.appendingPathComponent("connect-codex").path
    let after = try openSaved(
      conversation, in: folder,
      launcher: Support.fakeLauncher(argsByKind: [.codex: ["--new-session-gate", gate]]))
    let stream = try stream(of: after)
    stream.sendNow(try after.id(of: sent))
    pumpMain(
      until: { after.hub.isParentHandoffInProgress }, timeout: Support.timeout, "切替の開始")
    stream.sendNow(try after.id(of: added))
    XCTAssertEqual(
      Set(after.saved), [sent, added, waiting], "切替中に Orbe を終了しても、発言は予約に残る")

    XCTAssertTrue(FileManager.default.createFile(atPath: gate, contents: nil))
    pumpMain(
      until: { after.delivered.last == [waiting] && !after.hub.hasRunningTurn },
      timeout: Support.timeout, "残りの予約の送信")
    XCTAssertEqual(after.delivered.dropFirst(), [[sent, added], [waiting]])
    XCTAssertEqual(HarnessAutoFallbackProbe.handoffs(after.hub).map(\.toKind), [.codex])
    XCTAssertEqual(
      HarnessAutoFallbackProbe.outcomes(after.hub).map { outcome -> HarnessAgentKind? in
        guard case .completed(_, _, _, let meta) = outcome else { return nil }
        return meta?.kind
      }, [.codex, .codex])
    XCTAssertEqual(after.saved, [])
  }

  private func stream(of opened: Opened) throws -> HarnessStreamModel {
    try XCTUnwrap(opened.wc.harnessHost(of: opened.body)?.streamModel)
  }

  private func selectNextTurnCodex(in hub: HarnessHub) throws {
    XCTAssertEqual(
      try Support.awaitMain {
        await hub.handoffRoot(to: .codex, model: .explicit("fake-small"), origin: .manual)
      }, .appliesNextTurn)
  }
}
