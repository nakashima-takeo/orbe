import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessPalettesTests {
  func testReturnAndListSendQueuedInputsIntoRunningTurn() throws {
    let env = try makeLivePaletteWindow(
      "ws-queue", launcher: Support.fakeLauncher(defaultArgs: ["--steering"]))
    let (wc, window, stream, hub) = (env.wc, env.window, env.stream, env.hub)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    pumpMain(until: { stream.focusCoordinator.composerTextView != nil }, "入力欄がマウントされる")
    let composer = try XCTUnwrap(stream.focusCoordinator.composerTextView)
    window.makeFirstResponder(composer)
    let request = "!await-steer\n!await-steer\n!await-steer\n!hang"
    Support.startSteerableTurn(request, in: hub)
    let press = { (key: NSEvent.SpecialKey, repeating: Bool) in
      self.send(0, String(UnicodeScalar(key.rawValue)!), repeating: repeating, to: window)
    }
    let queued = { hub.queuedHumanInputs.map(\.shown) }
    let sent = { Support.deliveredItems(in: hub, sessionId: "s1").joined().map(\.shown) }

    for text in ["一", "二", "三", "四", "五"] {
      insertText(text, into: window)
      press(.rightArrow, false)
      XCTAssertEqual(wc.model.overlay, .none, "文があるときの → は一覧を開かない")
      press(.carriageReturn, false)
    }
    XCTAssertEqual(queued(), ["一", "二", "三", "四", "五"], "文があるときの Enter は予約になる")

    press(.carriageReturn, false)
    press(.carriageReturn, false)
    press(.carriageReturn, true)
    pumpMain(until: { sent().count == 3 }, timeout: Support.timeout, "空の Enter ごとに先頭の 1 件が届く")
    XCTAssertEqual(sent(), [request, "一", "二"])
    XCTAssertEqual(
      hub.queuedHumanInputs.map(\.isSendNowTarget), [true, true, true], "長押しの繰り返しでは送らない")

    press(.rightArrow, false)
    XCTAssertEqual(wc.model.overlay, .harnessQueuePopover)
    pumpMain(until: { window.firstResponder !== composer }, "一覧へフォーカスが移る")
    press(.leftArrow, false)
    XCTAssertEqual(wc.model.overlay, .none, "← で閉じる")
    XCTAssertEqual(queued(), ["三", "四", "五"], "閉じるだけでは送らない")

    pumpMain(until: { window.firstResponder === composer }, "閉じると入力欄へ戻る")
    press(.rightArrow, false)
    pumpMain(until: { window.firstResponder !== composer }, "一覧へフォーカスが移る")
    press(.downArrow, false)
    press(.carriageReturn, false)
    pumpMain(until: { sent().count == 4 }, timeout: Support.timeout, "選んだ予約が届く")
    XCTAssertEqual(sent().last, "四")
    XCTAssertEqual(queued(), ["三", "五"])
    XCTAssertEqual(wc.model.overlay, .none, "送ると閉じる")
  }

  func testReturnKeepsSendingQueuedInputsWhenPermissionArrives() throws {
    let env = try makeLivePaletteWindow(
      "ws-queue-permission", launcher: Support.fakeLauncher(defaultArgs: ["--steering"]))
    let (wc, window, stream, hub) = (env.wc, env.window, env.stream, env.hub)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    var clock: TimeInterval = 5_000
    stream.inquiryDock.confirmGuard.monotonicNow = { clock }
    pumpMain(until: { stream.focusCoordinator.composerTextView != nil }, "入力欄がマウントされる")
    let composer = try XCTUnwrap(stream.focusCoordinator.composerTextView)
    window.makeFirstResponder(composer)
    let request = "!await-steer\n!permission gate\n!await-steer\n!await-steer"
    Support.startSteerableTurn(request, in: hub)
    for text in ["一", "二", "三"] { hub.submitHuman(text) }
    let press = { (key: NSEvent.SpecialKey) in
      clock += 0.5
      self.send(0, String(UnicodeScalar(key.rawValue)!), to: window)
    }

    press(.carriageReturn)
    let inquiry = try Support.waitForPermission(in: hub, title: "gate")
    pumpMain(until: { stream.hasActiveInquiry }, "確認カードが出る")
    flush(window)
    XCTAssertTrue(window.firstResponder === composer, "送れる予約がある間は、確認が届いても入力欄に留まる")
    XCTAssertTrue(stream.sendsQueuedInputByReturn)

    press(.carriageReturn)
    XCTAssertEqual(hub.queuedHumanInputs.map(\.isSendNowTarget), [false, true])
    press(.carriageReturn)
    press(.carriageReturn)
    XCTAssertEqual(hub.queuedHumanInputs.map(\.isSendNowTarget), [false, false])
    XCTAssertEqual(hub.inquiries.map(\.id), [inquiry.id], "入力欄の Enter は確認に答えない")

    press(.tab)
    pumpMain(until: { stream.focusCoordinator.isDockFocused }, "Tab で確認カードへ移る")
    XCTAssertFalse(stream.showsComposerInput)
    press(.carriageReturn)
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertEqual(
      Support.deliveredItems(in: hub, sessionId: "s1").joined().map(\.shown),
      [request, "一", "二", "三"])
  }

  func testComposingTextNeitherSendsQueuedInputNorOpensList() throws {
    let env = try makeLivePaletteWindow(
      "ws-queue-ime", launcher: Support.fakeLauncher(defaultArgs: ["--steering"]))
    let (wc, window, stream, hub) = (env.wc, env.window, env.stream, env.hub)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    pumpMain(until: { stream.focusCoordinator.composerTextView != nil }, "入力欄がマウントされる")
    let composer = try XCTUnwrap(stream.focusCoordinator.composerTextView)
    window.makeFirstResponder(composer)
    Support.startSteerableTurn("!hang", in: hub)
    hub.submitHuman("一")
    hub.submitHuman("二")
    XCTAssertTrue(stream.sendsQueuedInputByReturn, "変換していなければ Enter で送れる")
    let pressWhileComposing = { (key: NSEvent.SpecialKey) in
      composer.setMarkedText(
        "へんかん", selectedRange: NSRange(location: 4, length: 0),
        replacementRange: NSRange(location: NSNotFound, length: 0))
      XCTAssertTrue(composer.hasMarkedText())
      self.send(0, String(UnicodeScalar(key.rawValue)!), to: window)
    }

    pressWhileComposing(.rightArrow)
    XCTAssertEqual(wc.model.overlay, .none, "変換中の → は一覧を開かない")
    pressWhileComposing(.carriageReturn)
    XCTAssertEqual(
      hub.queuedHumanInputs.prefix(2).map(\.isSendNowTarget), [true, true], "変換中の Enter は予約を送らない")
  }

  func testQueueListKeepsSelectedInputWhileQueueShrinks() throws {
    let inputs = ["一", "二", "三", "四"].map { HarnessQueuedInput($0) }
    let stream = DesignSceneFixtures.harnessQueueModel(inputs)
    let list = try XCTUnwrap(
      HarnessQueuePopoverModel(workspaceId: UUID(), tabId: 1, stream: stream))
    var dismissed = 0
    list.onDismiss = { dismissed += 1 }
    let selectedAfterLeaving = { (remaining: [HarnessQueuedInput]) -> String? in
      stream.previewSource?.queuedHumanInputs = remaining
      stream.syncRuntimeSnapshot()
      list.sync()
      return remaining.first { $0.id == list.selectedId }?.shown
    }

    list.move(2)
    XCTAssertEqual(selectedAfterLeaving([inputs[1], inputs[2], inputs[3]]), "三", "選んだ予約を保つ")
    XCTAssertEqual(selectedAfterLeaving([inputs[1], inputs[3]]), "四", "消えたら同じ位置の行を選ぶ")
    XCTAssertEqual(selectedAfterLeaving([inputs[1]]), "二", "末尾が消えたら前の行を選ぶ")

    let alreadySent = HarnessQueuedInput("送信済み", isSendNowTarget: false)
    XCTAssertEqual(selectedAfterLeaving([alreadySent]), "送信済み")
    list.activate()
    XCTAssertEqual(dismissed, 0, "割り込みを指示済みの予約は、確定しても送らず、一覧も閉じない")
    XCTAssertNil(selectedAfterLeaving([]))
    XCTAssertEqual(dismissed, 1, "予約が無くなったら閉じる")
  }
}
