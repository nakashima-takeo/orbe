import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ドック実 `NSEvent` 単一関門配送・`Esc` 中断＆350ms ガード・1 件 `Tab`/`⇧Tab` 往復と単体無動作、
/// 非ライブ遷移＆複数問い合わせ交代時の同期フォーカス退避、`responderKind` 窓フォールバックと `.other` `⌃C` 中断、
/// および `overlay == .none` での `insertIntoActiveHarnessComposer` を守る。
extension HarnessWindowFocusAndRoutingTests {
  /// `responder == .dock` への実 `NSEvent` 単一関門配送（未対応キー消費含む）、
  /// `Esc` の `.dockOther → .dock` 復帰＆350ms ガード・最小入力欄無動作・1 件 `Tab`/`⇧Tab` 往復＆単体無動作、
  /// および 350ms 経過後の質問 `.dock` `Esc` 一括中断を守る。
  func testDockSingleGateKeyDeliveryEscapeInterruptAndSingleInquiryTab() throws {
    let env = try makeLiveHarnessWindow(withWorkerRole: false)
    let (wc, window, _, _, stream, hub) = (
      env.wc, env.window, env.tab, env.body, env.stream, env.hub
    )
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    var clock: TimeInterval = 3_000
    stream.inquiryDock.monotonicNow = { clock }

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

    // 1. responder == .dock への実 NSEvent 配送: 数字 '2' 反映、未対応 'a' 消費。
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

    // 2. 到着時ガードを期限切れにしたうえで dockOther の Esc → dock へ復帰し、再起動した 350ms ガードが Esc 連打を抑止する。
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

  /// 1 件問い合わせ時の `Tab`/`⇧Tab`（最小入力欄表示中は往復、空欄離脱で畳まれ、非表示時は無動作）、
  /// 最小入力欄での `Esc` 無動作、および 350ms 経過後の質問 `.dock` `Esc` 一括中断を守る。
  private func assertSingleInquiryTabAndMinimalComposerEsc(
    stream: HarnessStreamModel,
    hub: HarnessHub,
    window: OrbeWindowFake,
    dock: NSView,
    advanceClock: (TimeInterval) -> Void
  ) throws {
    // 外部挿入で最小入力欄を展開し、下書きがある間は Esc 無動作・Tab / ⇧Tab で往復できる。
    stream.insertIntoComposer("次の指示")
    let composer = try awaitComposerLanding(
      stream: stream, window: window, "外部挿入で最小入力欄を展開して着地する")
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

    // 空かつ非変換で Tab 離脱すると最小入力欄が畳まれ、350ms ガードが再起動し、確認カード単体での 1 件 Tab / ⇧Tab は無動作。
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

    // 350ms 経過後の質問 .dock Esc で一括中断する。
    advanceClock(0.5)
    deliverKeyDown(NSEvent.key("\u{1b}", []), to: window)
    pumpMain(until: { hub.inquiries.isEmpty }, timeout: Support.timeout, "質問カードの Esc で一括中断する")
  }

  /// 複数問い合わせ交代・`!isOtherInputAvailable` での `.dockOther → dockFocusView` 同期退避と、
  /// 非ライブ遷移時の `hostView` 退避により `ownsKeyRouting` を失わない。
  func testFocusEvacuationOnActiveInquirySwitchOtherHiddenAndNonLiveTransition() throws {
    let env = try makeLiveHarnessWindow(withWorkerRole: true)
    let (wc, window, _, body, stream, hub) = (
      env.wc, env.window, env.tab, env.body, env.stream, env.hub
    )
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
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
      "Agent", ["role": "worker", "prompt": "!permission gate-ev"])
    hub.submitHuman("\(askLine)\n\(permLine)")
    pumpMain(until: { stream.inquiries.count == 2 }, timeout: Support.timeout)
    let questionId = try XCTUnwrap(stream.inquiries.first { !$0.isPermission }?.id)

    // 1a. 「その他」選択解除（!isOtherInputAvailable）で dockOther → dockFocusView へ同期退避。
    stream.inquiryDock.selectSingleOption(at: 1, focusOtherIfSelected: false)
    let views = try awaitFourRegionViews(stream: stream, window: window)
    window.makeFirstResponder(views.dockOther)
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .dockOther)
    stream.inquiryDock.selectSingleOption(at: 0, focusOtherIfSelected: false)
    XCTAssertTrue(window.firstResponder === views.dock, "!isOtherInputAvailable で dock へ退避")

    // 1b. 「その他」欄に焦点がある状態で回答送信して次問い合わせ（許可型）へ交代 → dockFocusView へ同期退避。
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
    XCTAssertTrue(body.hostView.ownsKeyRouting)

    // 2. 非ライブ遷移（.live → .failed）でドック焦点から hostView へ同期退避し ownsKeyRouting を保つ。
    body.binding = .failed("process crashed")
    flush(window)
    XCTAssertTrue(
      window.firstResponder === body.hostView, "非ライブ遷移時に hostView へ同期退避する")
    XCTAssertTrue(body.hostView.ownsKeyRouting)
  }

  /// 問い合わせなし・入力欄（`.composer`）焦点中からの `.live → .failed` 遷移で
  /// `hostView` へ同期退避し `ownsKeyRouting` を保つ。
  func testComposerFocusEvacuatesToHostOnNonLiveTransitionWithoutInquiries() throws {
    let env = try makeLiveHarnessWindow(withWorkerRole: false)
    let (wc, window, _, body, stream, _) = (
      env.wc, env.window, env.tab, env.body, env.stream, env.hub
    )
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return stream.focusCoordinator.composerTextView?.window != nil
      },
      timeout: Support.timeout)
    let composer = try XCTUnwrap(stream.focusCoordinator.composerTextView)
    XCTAssertTrue(stream.inquiries.isEmpty, "前提: 問い合わせなし")
    window.makeFirstResponder(composer)
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .composer)
    XCTAssertTrue(body.hostView.ownsKeyRouting)

    body.binding = .failed("composer-focus-crash")
    XCTAssertTrue(
      window.firstResponder === body.hostView,
      "問い合わせなし・入力欄焦点からの非ライブ遷移で同期的に hostView へ退避する")
    XCTAssertTrue(body.hostView.ownsKeyRouting)
  }

  /// `responderKind` の `hostView?.window` フォールバックと、通常稼働中 `.other` の
  /// 選択中 `⌃C` 素通し／空選択残留 `⌃C` 一括中断を守る。
  func testResponderKindWindowFallbackAndOtherCtrlC() throws {
    try verifyResponderKindWindowFallback()
  }

  /// `overlay == .none` かつ非焦点状態での `insertIntoActiveHarnessComposer` が
  /// `focusSelection()` により実焦点を入力欄へ移すことを守る。
  func testInsertIntoComposerWithOverlayNoneFocusesComposer() throws {
    let env = try makeLiveHarnessWindow(withWorkerRole: false)
    let (wc, window, _, _, stream, _) = (
      env.wc, env.window, env.tab, env.body, env.stream, env.hub
    )
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return stream.focusCoordinator.composerTextView?.window != nil
      },
      timeout: Support.timeout)
    let composer = try XCTUnwrap(stream.focusCoordinator.composerTextView)

    window.makeFirstResponder(nil)
    XCTAssertEqual(wc.model.overlay, .none)
    XCTAssertFalse(window.firstResponder === composer)

    XCTAssertTrue(wc.insertIntoActiveHarnessComposer("/review "))
    XCTAssertTrue(
      window.firstResponder === composer,
      "overlay == .none かつ非焦点状態でも focusSelection により実焦点が入力欄へ移る")
    XCTAssertEqual(stream.composer.draft, "/review ")
  }

  private func verifyResponderKindWindowFallback() throws {
    let env = try makeLiveHarnessWindow(withWorkerRole: false)
    let (wc, window, _, body, stream, hub) = (
      env.wc, env.window, env.tab, env.body, env.stream, env.hub
    )
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return stream.focusCoordinator.composerTextView?.window != nil
      },
      timeout: Support.timeout)
    let composer = try XCTUnwrap(stream.focusCoordinator.composerTextView)

    // windowNumber == 0 合成イベント（event.window == nil）でも hostView.window.firstResponder を参照する。
    let otherText = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 40))
    otherText.string = "selected stream text"
    otherText.setSelectedRange(NSRange(location: 0, length: 8))
    body.hostView.addSubview(otherText)
    let syntheticCtrlC = NSEvent.key("c", .control)
    XCTAssertNil(syntheticCtrlC.window, "前提: 合成イベントは window == nil")

    window.makeFirstResponder(composer)
    XCTAssertEqual(
      stream.focusCoordinator.responderKind(for: syntheticCtrlC, in: body.hostView), .composer)
    window.makeFirstResponder(body.hostView)
    XCTAssertEqual(
      stream.focusCoordinator.responderKind(for: syntheticCtrlC, in: body.hostView), .host)
    window.makeFirstResponder(otherText)
    XCTAssertEqual(
      stream.focusCoordinator.responderKind(for: syntheticCtrlC, in: body.hostView), .other,
      "未登録のテキスト選択ビュー等は .host ではなく .other と判定する")

    hub.submitHuman("!hang")
    pumpMain(until: { hub.hasRunningTurn && stream.hasRunningTurn }, timeout: Support.timeout)
    XCTAssertFalse(
      stream.handleLocalKeyDown(syntheticCtrlC), "テキスト選択中の .other での ⌃C は会話中断せず素通し")
    XCTAssertTrue(hub.hasRunningTurn)

    otherText.setSelectedRange(NSRange(location: 0, length: 0))
    XCTAssertTrue(
      stream.handleLocalKeyDown(syntheticCtrlC), "空選択の .other 残留状態での ⌃C は非確認待ちでも中断する")
    pumpMain(until: { !hub.hasRunningTurn }, timeout: Support.timeout, "空選択 .other の ⌃C で中断する")
    otherText.removeFromSuperview()
  }
}
