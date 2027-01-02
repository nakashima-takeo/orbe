import Foundation
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessTabRestoreTests {
  func testWorkStoppedByAFailedSwitchContinuesFromTheReturnedInputsAfterReopening() throws {
    for sendsNow in [false, true] {
      let folder = try makeDir("failed-switch-\(sendsNow)")
      let conversation = seededConversation(in: folder)
      let working = Support.fakeLauncher(defaultArgs: ["--steering"])
      let before = try openSaved(conversation, in: folder) { kind in
        guard kind != .codex else { throw HarnessHubError.invalidConversationId("launcher") }
        return try await working(kind)
      }
      let gate = TestScratch.caseDir.appendingPathComponent("finish-\(sendsNow)").path
      let request =
        "\(try Support.questionLine())\n!running step 手順\n!await-file \(gate)\n!finish step failed"
      Support.startSteerableTurn(request, in: before.hub)
      pumpMain(
        until: { !before.hub.pendingEntries(forSession: "s1").isEmpty }, timeout: Support.timeout,
        "質問した後の作業")
      try selectNextTurnCodex(in: before.hub)
      before.hub.submitHuman("!say Mac から")
      XCTAssertTrue(before.hub.queueHuman("!say デバイスから", id: UUID()))
      if sendsNow { try Support.sendNow("!say デバイスから", in: before.hub) }
      XCTAssertEqual(before.saved, ["!say Mac から", "!say デバイスから"])

      XCTAssertTrue(FileManager.default.createFile(atPath: gate, contents: nil))
      pumpMain(
        until: { before.hub.nextTurnModel?.failureText != nil }, timeout: Support.timeout, "切替の失敗")
      let returned = "!say Mac から\n!say デバイスから"
      XCTAssertEqual(try stream(of: before).composer.draft, returned)
      XCTAssertEqual(before.saved, [])
      before.quit()

      let log = HarnessPromptLog()
      let after = try openSaved(
        conversation, in: folder, launcher: Support.fakeLauncher(defaultArgs: log.launchArguments))
      XCTAssertEqual(after.body.queuedInputs, [])
      XCTAssertEqual(try stream(of: after).composer.draft, returned)
      try stream(of: after).submitComposer()
      Support.waitForOutcomes(in: after.hub, atLeast: 2)
      XCTAssertEqual(after.hub.rootSession.kind, .codex)
      XCTAssertEqual(after.delivered.dropFirst(), [[returned]])
      let prompt = try XCTUnwrap(log.texts.last)
      XCTAssertEqual(
        prompt.contains("以下の依頼の残りを続けてください。\n\n[利用者] \(request)"), sendsNow, prompt)
      after.quit()
    }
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

  func testAnInputBeingHandedOffIsNeitherLostNorRepeatedWheneverOrbeQuits() throws {
    for isDelivered in [false, true] {
      let folder = try makeDir("handoff-\(isDelivered)")
      let conversation = seededConversation(in: folder)
      let gate = TestScratch.caseDir.appendingPathComponent("finish-\(isDelivered)").path
      let log = HarnessPromptLog()
      let launcher = Support.fakeLauncher(defaultArgs: ["--steering"] + log.launchArguments)
      let (sent, cancelled) = ("!hang", "!say 取り消す")
      let before = try openSaved(conversation, in: folder, launcher: launcher)
      Support.startSteerableTurn("!say 作業中\n!await-file \(gate)", in: before.hub)
      try selectNextTurnCodex(in: before.hub)
      for text in [cancelled, sent] { before.hub.submitHuman(text) }
      let tab = try XCTUnwrap(before.wc.store.tab(forHarnessConversationId: conversation))
      let (sentId, cancelledId) = (try before.id(of: sent), try before.id(of: cancelled))
      try stream(of: before).sendNow(sentId)

      XCTAssertFalse(try before.wc.session.cancelQueuedInstruction(sentId, of: tab))
      XCTAssertTrue(try before.wc.session.cancelQueuedInstruction(cancelledId, of: tab))
      if isDelivered {
        XCTAssertTrue(FileManager.default.createFile(atPath: gate, contents: nil))
        pumpMain(
          until: { before.delivered.last == [sent] }, timeout: Support.timeout, "選んだモデルへの送信")
      }
      let saved = isDelivered ? [] : [sent]
      XCTAssertEqual(before.saved, saved)
      XCTAssertEqual(before.hub.queuedHumanInputs.map(\.shown), saved)
      before.quit()

      let after = try openSaved(conversation, in: folder, launcher: launcher)
      XCTAssertEqual(after.saved, saved)
      XCTAssertEqual(after.hub.rootSession.kind, isDelivered ? .codex : .claude)
      XCTAssertEqual(after.hub.nextTurnModel?.phase, isDelivered ? nil : .waiting)
      let promptsBefore = log.texts.count
      if isDelivered {
        after.hub.submitHuman("!say 続き")
      } else {
        try stream(of: after).sendNow(try after.id(of: sent))
      }
      pumpMain(
        until: { log.texts.count > promptsBefore }, timeout: Support.timeout, "開き直した後の送信")
      let prompt = try XCTUnwrap(log.texts.last)
      XCTAssertEqual(prompt.components(separatedBy: sent).count, 2, prompt)
      XCTAssertEqual(after.delivered.joined().filter { $0 == sent }.count, 1)
      XCTAssertEqual(after.hub.rootSession.kind, .codex)
      XCTAssertEqual(after.saved, [])
      after.quit()
    }
  }

  func testAModelSwitchFromADeviceIsRefusedWhileAnotherSwitchIsInProgress() throws {
    let folder = try makeDir("refused-switch")
    let conversation = seededConversation(in: folder)
    let gate = TestScratch.caseDir.appendingPathComponent("connect-codex").path
    let opened = try openSaved(
      conversation, in: folder,
      launcher: Support.fakeLauncher(argsByKind: [.codex: ["--new-session-gate", gate]]))
    let tab = try XCTUnwrap(opened.wc.store.tab(forHarnessConversationId: conversation))
    Task { await opened.hub.handoffRoot(to: .codex) }
    pumpMain(
      until: { opened.hub.isParentHandoffInProgress }, timeout: Support.timeout, "切替の開始")

    XCTAssertThrowsError(
      try opened.wc.session.controlSendInstruction(
        SendInstructionRequest(
          tabId: tab.id, text: "/model fake-large", requestId: UUID(), queue: true))
    ) {
      XCTAssertEqual(($0 as? ControlError)?.code, -32000)
    }

    XCTAssertTrue(FileManager.default.createFile(atPath: gate, contents: nil))
    pumpMain(
      until: { opened.hub.rootSession.kind == .codex }, timeout: Support.timeout, "切替の成立")
    nextTurn()
    XCTAssertNil(opened.hub.nextTurnModel)
    XCTAssertEqual(opened.hub.rootSession.currentModel, "fake-small", "断った切り替えは、後から行わない")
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
