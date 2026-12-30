import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessWindowFocusAndRoutingTests {
  func testDockSingleGateKeyDeliveryEscapeInterruptAndSingleInquiryTab() throws {
    let env = try makeLiveHarnessWindow(withWorkerAgent: false)
    let (wc, window, _, _, stream, hub) = (
      env.wc, env.window, env.tab, env.body, env.stream, env.hub
    )
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    var clock: TimeInterval = 3_000
    stream.inquiryDock.confirmGuard.monotonicNow = { clock }

    let askLine = try Support.toolLine(
      "AskUserQuestion",
      [
        "questions": [
          [
            "question": "案を選んでください", "header": "案",
            "options": [
              ["label": "A", "description": "案A"],
              ["label": "B", "description": "案B"],
            ],
            "multiSelect": false,
          ]
        ]
      ])
    hub.submitHuman(askLine)
    pumpMain(until: { stream.inquiries.count == 1 }, timeout: Support.timeout)
    let inquiryId = try XCTUnwrap(stream.inquiries.first?.id)

    stream.inquiryDock.selectSingleOption(at: 2, focusOtherIfSelected: false)
    let views = try awaitFourRegionViews(stream: stream, window: window)
    stream.inquiryDock.selectSingleOption(at: 0, focusOtherIfSelected: false)
    window.makeFirstResponder(views.dock)
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .dock)

    deliverKeyDown(NSEvent.key("2", []), to: window)
    XCTAssertEqual(
      stream.inquiryDock.questionDraft(for: inquiryId, count: 1).items[0].selectedOptionIndex, 1,
      "dock 焦点中の実 NSEvent '2' がドック選択へ届く")
    deliverKeyDown(NSEvent.key("a", []), to: window)
    XCTAssertTrue(window.firstResponder === views.dock, "未対応キーでドックから焦点が外れない")
    XCTAssertEqual(
      stream.inquiryDock.questionDraft(for: inquiryId, count: 1).items[0].selectedOptionIndex, 1,
      "未対応キーが選択状態を変えない")
    XCTAssertEqual(views.composer.string, "", "未対応キーが入力欄へ漏れない")

    stream.inquiryDock.selectSingleOption(at: 2, focusOtherIfSelected: false)
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return stream.focusCoordinator.dockOtherTextView?.window != nil
      },
      timeout: Support.timeout)
    let otherView = try XCTUnwrap(stream.focusCoordinator.dockOtherTextView)
    clock += 0.5
    window.makeFirstResponder(otherView)
    deliverKeyDown(NSEvent.key("\u{1b}", []), to: window)
    XCTAssertTrue(window.firstResponder === views.dock, "dockOther の Esc で dock へ復帰")
    deliverKeyDown(NSEvent.key("\u{1b}", []), to: window)
    XCTAssertEqual(hub.inquiries.count, 1, "dockOther 復帰直後 350ms の Esc 連打では中断しない")

    try assertSingleInquiryTabAndMinimalComposerEsc(
      stream: stream, hub: hub, window: window, dock: views.dock,
      advanceClock: { clock += $0 })
  }

  private func assertSingleInquiryTabAndMinimalComposerEsc(
    stream: HarnessStreamModel,
    hub: HarnessHub,
    window: OrbeWindowFake,
    dock: NSView,
    advanceClock: (TimeInterval) -> Void
  ) throws {
    expandMinimalComposerDuringInquiry("次の指示", stream: stream)
    let composer = try awaitComposerLanding(
      stream: stream, window: window, "最小入力欄を展開して着地する")
    deliverKeyDown(NSEvent.key("\u{1b}", []), to: window)
    XCTAssertTrue(window.firstResponder === composer, "確認待ち中の最小入力欄での Esc は無動作")
    XCTAssertEqual(hub.inquiries.count, 1)

    advanceClock(0.5)
    deliverKeyDown(NSEvent.key("\t", []), to: window)
    XCTAssertTrue(window.firstResponder === dock, "下書きあり最小入力欄から Tab で確認カードへ移る")
    XCTAssertTrue(stream.showsComposerInput, "下書きありでは入力欄を畳まない")
    deliverKeyDown(NSEvent.key("\u{1b}", []), to: window)
    XCTAssertEqual(hub.inquiries.count, 1, ".composer → .dock 進入直後 350ms の Esc はガードで抑止する")
    deliverKeyDown(NSEvent.key("\t", []), to: window)
    XCTAssertTrue(window.firstResponder === composer, "1 件・最小入力欄表示中の dock Tab で入力欄へ戻る")
    deliverKeyDown(NSEvent.key("\t", []), to: window)
    XCTAssertTrue(window.firstResponder === dock)
    deliverKeyDown(NSEvent.key("\u{19}", .shift), to: window)
    XCTAssertTrue(window.firstResponder === composer, "1 件・最小入力欄表示中の dock ⇧Tab で入力欄へ戻る")
    XCTAssertEqual(stream.composer.draft, "次の指示", "往復で下書きを失わない")

    stream.composer.updateDraftFromUser("")
    advanceClock(0.5)
    deliverKeyDown(NSEvent.key("\t", []), to: window)
    XCTAssertTrue(window.firstResponder === dock)
    XCTAssertFalse(stream.showsComposerInput, "空の最小入力欄から Tab で畳んで確認カードへ移る")
    deliverKeyDown(NSEvent.key("\u{1b}", []), to: window)
    XCTAssertEqual(hub.inquiries.count, 1, "空最小入力欄の折りたたみ Tab 直後 350ms の Esc もガードで抑止する")
    deliverKeyDown(NSEvent.key("\t", []), to: window)
    XCTAssertTrue(window.firstResponder === dock, "確認カード単体・1 件時の Tab は無動作")
    XCTAssertFalse(stream.showsComposerInput)
    deliverKeyDown(NSEvent.key("\u{19}", .shift), to: window)
    XCTAssertTrue(window.firstResponder === dock, "確認カード単体・1 件時の ⇧Tab は無動作")
    XCTAssertFalse(stream.showsComposerInput)

    advanceClock(0.5)
    deliverKeyDown(NSEvent.key("\u{1b}", []), to: window)
    pumpMain(until: { hub.inquiries.isEmpty }, timeout: Support.timeout, "質問カードの Esc で一括中断する")
  }

  func testFocusEvacuationOnActiveInquirySwitchOtherHiddenAndNonLiveTransition() throws {
    let env = try makeLiveHarnessWindow(withWorkerAgent: true)
    let (wc, window, _, body, stream, hub) = (
      env.wc, env.window, env.tab, env.body, env.stream, env.hub
    )
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }

    let askLine = try Support.toolLine(
      "AskUserQuestion",
      [
        "questions": [
          [
            "question": "選択", "header": "確認",
            "options": [["label": "A", "description": "案A"]], "multiSelect": false,
          ]
        ]
      ])
    let permLine = try Support.toolLine(
      "Agent", ["agent": "worker", "prompt": "!permission gate-ev"])
    hub.submitHuman("\(askLine)\n\(permLine)")
    pumpMain(until: { stream.inquiries.count == 2 }, timeout: Support.timeout)
    let questionId = try XCTUnwrap(stream.inquiries.first { !$0.isPermission }?.id)

    stream.inquiryDock.selectSingleOption(at: 1, focusOtherIfSelected: false)
    let views = try awaitFourRegionViews(stream: stream, window: window)
    window.makeFirstResponder(views.dockOther)
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .dockOther)
    stream.inquiryDock.selectSingleOption(at: 0, focusOtherIfSelected: false)
    XCTAssertTrue(window.firstResponder === views.dock, "!isOtherInputAvailable で dock へ退避")

    stream.inquiryDock.selectSingleOption(at: 1, focusOtherIfSelected: false)
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return stream.focusCoordinator.dockOtherTextView?.window != nil
      },
      timeout: Support.timeout)
    window.makeFirstResponder(try XCTUnwrap(stream.focusCoordinator.dockOtherTextView))
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .dockOther)
    try hub.answer(inquiryId: questionId, with: .question(answers: ["free"]))
    pumpMain(until: { stream.inquiries.count == 1 }, timeout: Support.timeout)
    flush(window)
    XCTAssertTrue(
      window.firstResponder === views.dock,
      "複数問い合わせ交代で dockOther が消えても NSWindow へ落ちず dockFocusView へ退避する")
    XCTAssertTrue(env.host.ownsKeyRouting)

    body.binding = .failed("process crashed")
    flush(window)
    XCTAssertTrue(
      window.firstResponder === env.host, "非ライブ遷移時に hostView へ同期退避する")
    XCTAssertTrue(env.host.ownsKeyRouting)
  }
}
