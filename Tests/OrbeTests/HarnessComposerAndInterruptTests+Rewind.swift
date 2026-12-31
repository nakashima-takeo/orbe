import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessComposerAndInterruptTests {
  func testEscapeTwiceChoosesAPastUtteranceAndEscapeReturnsToTheConversation() throws {
    var opened: [String] = []
    let actions = HarnessStreamActions(
      onOpenModelPalette: { opened.append("モデル") },
      onOpenApprovalPolicyPalette: { opened.append("承認") },
      onOpenSessionsPalette: { opened.append("セッション") },
      onOpenStashPopover: { opened.append("Stash") })
    let env = try makeRewindableStream(kind: .codex, actions: actions)
    let (hub, body, stream) = (env.hub, env.body, env.stream)
    defer { close(env) }
    let spoken = ["りんご\n!say はい", "失敗\n!say 途中\n!prompt-error", "みかん\n!say はい"]
    for text in spoken { speak(text, in: hub) }
    pumpMain(until: { self.shownUtterances(in: stream) == spoken }, "発話の表示")
    stream.composer.updateDraftFromUser("書きかけ")
    let entries = hub.entries(forSession: "s1")

    pressEscape(in: stream, times: 2)
    XCTAssertEqual(stream.composer.draft, spoken[2])
    XCTAssertEqual(shownUtterances(in: stream), Array(spoken[..<2]))
    passConfirmGuard(in: stream)
    stream.submitComposer()
    XCTAssertEqual(stream.composer.draft, spoken[2], "戻せない発話は送れない")
    for expected in [spoken[1], spoken[0], spoken[0]] {
      XCTAssertTrue(stream.handleComposerMoveCommand(.moveUp))
      XCTAssertEqual(stream.composer.draft, expected)
    }
    XCTAssertEqual(shownUtterances(in: stream), [])
    XCTAssertTrue(stream.handleComposerMoveCommand(.moveDown))
    XCTAssertEqual(stream.composer.draft, spoken[1])

    let openControls = {
      stream.openModelPalette()
      stream.openApprovalPolicyPalette()
      stream.openSessionsPalette()
    }
    openControls()
    stream.handleStashKey()
    XCTAssertEqual(opened, [], "選択中は会話の設定と Stash を操作できない")
    XCTAssertEqual(body.stash.items, [])

    stream.composer.updateDraftFromUser("書き換え")
    XCTAssertFalse(stream.handleComposerMoveCommand(.moveUp), "書き換えた後はカーソルが動く")
    XCTAssertEqual(stream.composer.draft, "書き換え")

    pressEscape(in: stream)
    XCTAssertEqual(stream.composer.draft, "書きかけ")
    XCTAssertEqual(shownUtterances(in: stream), spoken)
    XCTAssertEqual(hub.entries(forSession: "s1"), entries)
    XCTAssertEqual(body.stash.items, [], "送っていない書き換えは残さない")
    openControls()
    XCTAssertEqual(opened, ["モデル", "承認", "セッション"])
  }

  func testAnUnsentRewrittenUtteranceStaysInTheComposerUntilItIsSent() throws {
    let gate = TestScratch.caseDir.appendingPathComponent("connection.gate")
    let cases = [("接続の失敗", ["--reject-fork"]), ("取消", ["--new-session-gate", gate.path])]
    for (name, arguments) in cases {
      FileManager.default.createFile(atPath: gate.path, contents: nil)
      let env = try makeRewindableStream(arguments: arguments)
      let (hub, body, stream) = (env.hub, env.body, env.stream)
      defer { close(env) }
      for word in ["りんご", "みかん"] { speak("\(word)\n!say はい", in: hub) }
      try FileManager.default.removeItem(at: gate)
      let entries = hub.entries(forSession: "s1")
      stream.composer.updateDraftFromUser("書きかけ")
      let rewrite = {
        self.pressEscape(in: stream, times: 2)
        stream.composer.updateDraftFromUser("書き換え")
        stream.submitComposer()
        XCTAssertEqual(stream.composer.draft, "書き換え", "\(name): 開始の直後は送らない")
        self.passConfirmGuard(in: stream)
        stream.submitComposer()
        XCTAssertFalse(stream.canCompose, "\(name): 確定中は入力できない")
      }

      stream.presentTransientHandoffError("CLI の切替の失敗")
      rewrite()
      XCTAssertNil(stream.transientHandoffError, name)
      if name == "取消" { pressEscape(in: stream, times: 2) }
      pumpMain(until: { stream.canCompose }, timeout: Support.timeout, name)

      XCTAssertEqual(stream.composer.draft, "書き換え", name)
      XCTAssertEqual(hub.entries(forSession: "s1"), entries, name)
      XCTAssertEqual(body.stash.items, [], name)
      XCTAssertEqual(stream.rewindSelection?.hasFailed, name == "接続の失敗", name)
      if name == "接続の失敗" { stream.stepRewind(.previous) }
      pressEscape(in: stream)
      XCTAssertEqual(stream.composer.draft, "書きかけ", name)
      XCTAssertEqual(body.stash.items.map(\.text), ["書き換え"], name)
      guard name == "取消" else { continue }

      FileManager.default.createFile(atPath: gate.path, contents: nil)
      rewrite()
      pumpMain(
        until: { hub.queuedHumanInputs.isEmpty && !stream.isRewinding && !hub.hasRunningTurn },
        timeout: Support.timeout, "送り直した発話への応答")
      XCTAssertEqual(shownUtterances(in: stream), ["りんご\n!say はい", "書き換え"])
      XCTAssertEqual(stream.composer.draft, "")
      XCTAssertEqual(body.stash.items.map(\.text), ["書きかけ", "書き換え"])
    }
  }

  func testATurnThatStartsMidwayIsNotInterruptedAndTheTextIsKept() throws {
    let env = try makeRewindableStream()
    let (hub, body, stream) = (env.hub, env.body, env.stream)
    defer { close(env) }
    speak("りんご\n!say はい", in: hub)
    stream.composer.updateDraftFromUser("書きかけ")
    pumpMain(until: { stream.escapeOperation == .rewind }, "巻き戻せる")

    pressEscape(in: stream)
    startTurn(in: hub, shownBy: stream)
    pressEscape(in: stream)
    XCTAssertNil(try XCTUnwrap(hub.rootSession.turn).cancelled, "始まったばかりの応答を止めない")
    XCTAssertEqual(stream.composer.draft, "書きかけ")
    pressEscape(in: stream)
    XCTAssertNotNil(
      try XCTUnwrap(hub.rootSession.turn).cancelled, "前提: 応答を止める Escape なら、中断は待たずに記録される")
    pumpMain(until: { stream.escapeOperation == .rewind }, timeout: Support.timeout, "応答の中断")

    pressEscape(in: stream, times: 2)
    stream.composer.updateDraftFromUser("書き換え")
    startTurn(in: hub, shownBy: stream)

    XCTAssertEqual(stream.composer.draft, "書きかけ")
    XCTAssertEqual(body.stash.items.map(\.text), ["書き換え"])
  }

  func testRewindingWhileBrowsingTheInputHistoryKeepsTheDraft() throws {
    let env = try makeRewindableStream(
      actions: HarnessStreamActions(loadInputHistory: { _ in ["過去の入力"] }))
    let stream = env.stream
    defer { close(env) }
    speak("りんご\n!say はい", in: env.hub)
    pumpMain(until: { stream.escapeOperation == .rewind }, "巻き戻せる")
    stream.composer.updateDraftFromUser("書きかけ")
    XCTAssertTrue(stream.handleComposerMoveCommand(.moveUp))
    XCTAssertEqual(stream.composer.draft, "過去の入力", "前提: ↑ で入力履歴を見ている")

    pressEscape(in: stream, times: 2)
    XCTAssertEqual(stream.composer.draft, "りんご\n!say はい")
    pressEscape(in: stream)

    XCTAssertEqual(stream.composer.draft, "書きかけ")
  }

  private func makeRewindableStream(
    kind: HarnessAgentKind = .claude, arguments: [String] = [],
    actions: HarnessStreamActions = .none
  ) throws -> LiveStreamFixture {
    let env = try makeLiveStream(
      actions: actions, kind: kind,
      launcher: Support.fakeLauncher(defaultArgs: ["--context-positions"] + arguments))
    env.body.acceptUnsentRewind = { [weak stream = env.stream] submission, failure in
      MainActor.assumeIsolated {
        stream?.resumeRewind(from: submission, failure: failure) ?? false
      }
    }
    env.stream.focusCoordinator.setSimulatedFocus(.composer)
    env.stream.rewindConfirmGuard.monotonicNow = { 0 }
    return env
  }

  private func close(_ env: LiveStreamFixture) {
    env.body.detachForClose()
    Support.shutdown(env.hub)
  }

  private func speak(_ text: String, in hub: HarnessHub) {
    let count = Support.outcomeCount(in: hub)
    hub.submitHuman(text)
    Support.waitForOutcomes(in: hub, atLeast: count + 1)
  }

  private func startTurn(in hub: HarnessHub, shownBy stream: HarnessStreamModel) {
    hub.submitHuman("!hang")
    pumpMain(
      until: { hub.rootSession.turn != nil && stream.canInterrupt }, timeout: Support.timeout,
      "応答の開始")
  }

  private func pressEscape(in stream: HarnessStreamModel, times: Int = 1) {
    for _ in 0..<times { XCTAssertTrue(stream.handleLocalKeyDown(.key("\u{1b}", []))) }
  }

  private func passConfirmGuard(in stream: HarnessStreamModel) {
    let passed = stream.rewindConfirmGuard.monotonicNow() + HarnessConfirmGuard.interval * 2
    stream.rewindConfirmGuard.monotonicNow = { passed }
  }

  private func shownUtterances(in stream: HarnessStreamModel) -> [String] {
    stream.displayedItems.compactMap {
      if case .userTurn(_, let text) = $0.kind { text } else { nil }
    }
  }
}
