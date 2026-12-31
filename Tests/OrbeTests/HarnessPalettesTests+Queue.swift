import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

private enum QueueListOpening: CaseIterable {
  case closed
  case arrowKey
  case click
}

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
    XCTAssertEqual(
      hub.queuedHumanInputs.map(\.isSendNowTarget), [true, true, true], "閉じるだけでは送らない")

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
    for opening in QueueListOpening.allCases {
      try verifyReturnKeepsSendingQueuedInputs(listOpening: opening)
    }
  }

  private func verifyReturnKeepsSendingQueuedInputs(listOpening: QueueListOpening) throws {
    let env = try makeLivePaletteWindow(
      "ws-queue-permission-\(listOpening)",
      launcher: Support.fakeLauncher(defaultArgs: ["--steering"]))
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
    let sendable = { hub.queuedHumanInputs.filter(\.isSendNowTarget).map(\.shown) }

    if listOpening == .closed {
      press(.carriageReturn)
    } else {
      openQueueList(by: listOpening, in: env)
      try Support.sendNow("一", in: hub)
    }
    let inquiry = try Support.waitForPermission(in: hub, title: "gate")
    pumpMain(until: { stream.hasActiveInquiry }, "確認カードが出る")
    flush(window)
    XCTAssertEqual(sendable(), ["二", "三"])

    switch listOpening {
    case .closed: break
    case .arrowKey:
      press(.carriageReturn)
      XCTAssertEqual(sendable(), ["三"], "一覧の Enter は選んだ予約を送る")
    case .click: send(53, "\u{1b}", to: window)
    }
    XCTAssertEqual(wc.model.overlay, .none, "\(listOpening)")
    flush(window)
    XCTAssertTrue(
      window.firstResponder === composer, "\(listOpening): 送れる予約がある間に確認が届いたら、入力欄に留まる")
    XCTAssertTrue(stream.sendsQueuedInputByReturn, "\(listOpening)")

    let remaining = sendable()
    for sent in 1...remaining.count {
      press(.carriageReturn)
      XCTAssertEqual(sendable(), Array(remaining.dropFirst(sent)), "\(listOpening)")
    }
    press(.carriageReturn)
    XCTAssertEqual(hub.inquiries.map(\.id), [inquiry.id], "\(listOpening): 入力欄の Enter は確認に答えない")

    press(.tab)
    pumpMain(until: { stream.focusCoordinator.isDockFocused }, "Tab で確認カードへ移る")
    XCTAssertFalse(stream.showsComposerInput)
    press(.carriageReturn)
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertEqual(
      Support.deliveredItems(in: hub, sessionId: "s1").joined().map(\.shown),
      [request, "一", "二", "三"], "\(listOpening)")
  }

  private func openQueueList(by opening: QueueListOpening, in env: LivePaletteWindow) {
    if opening == .click {
      env.window.makeFirstResponder(env.wc.harnessHost(of: env.body))
    }
    let origin = env.window.firstResponder
    if opening == .click {
      env.stream.openQueuePopover()
    } else {
      send(0, String(UnicodeScalar(NSEvent.SpecialKey.rightArrow.rawValue)!), to: env.window)
    }
    pumpMain(until: { env.window.firstResponder !== origin }, "一覧へフォーカスが移る")
  }

  func testClosingListWithNothingToSendLandsOnPermissionThatArrived() throws {
    let env = try makeLivePaletteWindow(
      "ws-queue-all-sent", launcher: Support.fakeLauncher(defaultArgs: ["--steering"]))
    let (wc, window, stream, hub) = (env.wc, env.window, env.stream, env.hub)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    pumpMain(until: { stream.focusCoordinator.composerTextView != nil }, "入力欄がマウントされる")
    window.makeFirstResponder(stream.focusCoordinator.composerTextView)
    let gate = TestScratch.caseDir.appendingPathComponent("gate").path
    Support.startSteerableTurn("!await-file \(gate)\n!permission gate", in: hub)
    for text in ["!steer hang", "二"] { try Support.queueAndSendNow(text, in: hub) }
    stream.openQueuePopover()
    XCTAssertEqual(wc.model.overlay, .harnessQueuePopover)

    XCTAssertTrue(FileManager.default.createFile(atPath: gate, contents: nil))
    _ = try Support.waitForPermission(in: hub, title: "gate")
    pumpMain(until: { stream.hasActiveInquiry }, "確認カードが出る")
    flush(window)
    send(53, "\u{1b}", to: window)

    pumpMain(until: { stream.focusCoordinator.isDockFocused }, "送れる予約が無ければ、閉じると確認カードへ移る")
    XCTAssertFalse(stream.showsComposerInput)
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
    for text in ["一", "二", "三"] { hub.submitHuman(text) }
    let sendable = { hub.queuedHumanInputs.filter(\.isSendNowTarget).map(\.shown) }
    let press = { (key: NSEvent.SpecialKey) in
      self.send(0, String(UnicodeScalar(key.rawValue)!), to: window)
    }
    let pressWhileComposing = { (key: NSEvent.SpecialKey) in
      composer.setMarkedText(
        "へんかん", selectedRange: NSRange(location: 4, length: 0),
        replacementRange: NSRange(location: NSNotFound, length: 0))
      XCTAssertTrue(composer.hasMarkedText())
      press(key)
    }

    press(.rightArrow)
    XCTAssertEqual(wc.model.overlay, .harnessQueuePopover, "変換していなければ、→ を押した時点で一覧が開く")
    pumpMain(until: { window.firstResponder !== composer }, "一覧へフォーカスが移る")
    press(.leftArrow)
    pumpMain(until: { window.firstResponder === composer }, "閉じると入力欄へ戻る")
    press(.carriageReturn)
    XCTAssertEqual(sendable(), ["二", "三"], "変換していなければ、Enter を押した時点で先頭の予約を送る")

    pressWhileComposing(.rightArrow)
    XCTAssertEqual(wc.model.overlay, .none, "変換中の → は一覧を開かない")
    pressWhileComposing(.carriageReturn)
    XCTAssertEqual(sendable().prefix(2), ["二", "三"], "変換中の Enter は予約を送らない")
  }

  func testOpenQueueListFollowsQueueAndStaysOpenDuringInquiry() throws {
    let env = try makeLivePaletteWindow(
      "ws-queue-live", launcher: Support.fakeLauncher(defaultArgs: ["--steering"]))
    let (wc, hub) = (env.wc, env.hub)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    Support.startSteerableTurn("!await-steer\n!permission gate", in: hub)
    for text in ["一", "二", "三"] { hub.submitHuman(text) }
    wc.showHarnessQueuePopover(for: env.tab)
    let list = try XCTUnwrap(wc.model.harnessQueuePopover)

    try Support.sendNow("一", in: hub)
    let inquiry = try Support.waitForPermission(in: hub, title: "gate")
    pumpMain(until: { env.stream.hasActiveInquiry }, "確認カードが出る")
    XCTAssertTrue(wc.model.harnessQueuePopover === list, "確認が届いても閉じない")
    XCTAssertEqual(list.inputs.map(\.shown), ["二", "三"])
    XCTAssertEqual(list.selectedId, list.inputs.first?.id, "選んでいた予約が届いたら次の予約を選ぶ")

    try hub.answer(inquiryId: inquiry.id, with: .permission(optionId: "allow"))
    pumpMain(
      until: { wc.model.overlay == .none }, timeout: Support.timeout, "予約が無くなったら閉じる")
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
  }
}
