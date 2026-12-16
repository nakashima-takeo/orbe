import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ドック実 `NSEvent` 単一関門配送・`Esc` 段階離脱・1 件 `Tab`/`⇧Tab` 復路、
/// 非ライブ遷移＆複数問い合わせ交代時の同期フォーカス退避、`responderKind` 窓フォールバック、
/// `overlay == .none` での `insertIntoActiveHarnessComposer`、および `unregister` 一致解除を守る。
extension HarnessWindowFocusAndRoutingTests {
  /// `responder == .dock` への実 `NSEvent` 単一関門配送（未対応キー消費含む）、
  /// `Esc` の `dockOther → dock → composer` 段階離脱、および 1 件問い合わせ時の `Tab`/`⇧Tab` 復路を守る。
  func testDockSingleGateKeyDeliveryEscStagedExitAndSingleInquiryTabReturn() throws {
    let env = try makeLiveHarnessWindow(withWorkerRole: false)
    let (wc, window, _, _, stream, hub) = (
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
    XCTAssertTrue(
      stream.handleLocalKeyDown(NSEvent.key("a", [])), "dock 焦点中の未対応キーは消費する")
    XCTAssertEqual(views.composer.string, "", "未対応キーが入力欄へ漏れない")

    // 2. Esc 段階離脱: dockOther → dock → composer。
    stream.inquiryDock.selectSingleOption(at: 2, focusOtherIfSelected: false)
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return stream.focusCoordinator.dockOtherTextView?.window != nil
      },
      timeout: Support.timeout)
    let otherView = try XCTUnwrap(stream.focusCoordinator.dockOtherTextView)
    window.makeFirstResponder(otherView)
    deliverKeyDown(NSEvent.key("\u{1b}", []), to: window)
    XCTAssertTrue(window.firstResponder === views.dock, "dockOther の Esc で dock へ離脱")
    deliverKeyDown(NSEvent.key("\u{1b}", []), to: window)
    XCTAssertTrue(window.firstResponder === views.composer, "dock の Esc で composer へ離脱")

    try assertSingleInquiryTabRoundTripAndDraftEsc(stream: stream, window: window, dock: views.dock)
  }

  /// 1 件問い合わせ時の `Tab`/`⇧Tab` 往復（空の入力欄は畳み、dock からは展開して戻る）と、
  /// 下書きありの入力欄からの `Esc` 往復（展開と下書きを保つ）を守る。
  private func assertSingleInquiryTabRoundTripAndDraftEsc(
    stream: HarnessStreamModel, window: OrbeWindowFake, dock: NSView
  ) throws {
    // 1 件問い合わせ時の Tab / ⇧Tab: 空の入力欄は畳んで dock へ、dock からは予約入力を展開して入力欄へ戻る。
    deliverKeyDown(NSEvent.key("\t", []), to: window)
    XCTAssertTrue(window.firstResponder === dock)
    XCTAssertFalse(stream.showsComposerInput, "空の入力欄から Tab で畳んで確認カードへ移る")
    deliverKeyDown(NSEvent.key("\t", []), to: window)
    _ = try awaitComposerLanding(
      stream: stream, window: window, "1 件時の dock Tab で予約入力を展開して入力欄へ戻る")
    deliverKeyDown(NSEvent.key("\t", []), to: window)
    XCTAssertTrue(window.firstResponder === dock)
    deliverKeyDown(NSEvent.key("\u{19}", .shift), to: window)
    let composer = try awaitComposerLanding(
      stream: stream, window: window, "1 件時の dock ⇧Tab で予約入力を展開して入力欄へ戻る")

    // 下書きありの入力欄から Esc: 展開を保ったまま確認カードへ移り、dock の Esc で同じ入力欄へ戻る。
    stream.composer.updateDraftFromUser("次の指示")
    deliverKeyDown(NSEvent.key("\u{1b}", []), to: window)
    XCTAssertTrue(window.firstResponder === dock, "下書きありの Esc で確認カードへ移る")
    XCTAssertTrue(stream.showsComposerInput, "下書きありでは入力欄を畳まない")
    deliverKeyDown(NSEvent.key("\u{1b}", []), to: window)
    XCTAssertTrue(window.firstResponder === composer, "dock の Esc で展開済みの入力欄へ即着地する")
    XCTAssertEqual(stream.composer.draft, "次の指示", "往復で下書きを失わない")
    stream.composer.updateDraftFromUser("")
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

  /// `responderKind` の `hostView?.window` フォールバック（`.other` 判定での `⌃C` 素通し含む）と
  /// `unregister` の `===` 一致解除を守る。
  func testResponderFallbackAndUnregisterIdentityGuard() throws {
    try verifyResponderKindWindowFallback()
    verifyUnregisterIdentityGuards()
  }

  /// `overlay == .none` かつ右シートブラウザ焦点中での `insertIntoActiveHarnessComposer` が
  /// `focusSelection()` により実焦点を入力欄へ移すことを守る。
  func testInsertIntoComposerWithOverlayNoneYieldsRightSheetFocus() throws {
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

    wc.setBrowserMode(.sheet, animated: false, focusingBrowser: true)
    XCTAssertEqual(wc.model.overlay, .none)
    XCTAssertTrue(wc.browserWasFocused)
    XCTAssertFalse(window.firstResponder === composer)

    XCTAssertTrue(wc.insertIntoActiveHarnessComposer("/review "))
    XCTAssertFalse(wc.browserWasFocused)
    XCTAssertTrue(
      window.firstResponder === composer,
      "overlay == .none かつ右シート焦点中でも focusSelection により実焦点が入力欄へ移る")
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
    XCTAssertFalse(stream.handleLocalKeyDown(syntheticCtrlC), ".other 焦点中の ⌃C は会話中断せず素通し")
    XCTAssertTrue(hub.hasRunningTurn)
    otherText.removeFromSuperview()
  }

  private func verifyUnregisterIdentityGuards() {
    // unregister は === 一致時のみクリアし、新旧ビュー交差で新ビュー参照を消さない。
    let coord = HarnessFocusCoordinator()
    let metrics = MessageTextView.Metrics(
      font: .systemFont(ofSize: 13), height: 22, lineHeight: 22, leading: 0, trailing: 0)
    let compA = MessageTextView(metrics: metrics)
    let compB = MessageTextView(metrics: metrics)
    coord.registerComposer(compA)
    coord.registerComposer(compB)
    coord.unregisterComposer(compA)
    XCTAssertTrue(coord.composerTextView === compB, "旧ビューの unregister は新ビューを消さない")
    coord.unregisterComposer(compB)
    XCTAssertNil(coord.composerTextView)

    let dockA = HarnessInquiryFocusView()
    let dockB = HarnessInquiryFocusView()
    coord.registerDockFocus(dockA)
    coord.registerDockFocus(dockB)
    coord.unregisterDockFocus(dockA)
    XCTAssertTrue(coord.dockFocusView === dockB)
    coord.unregisterDockFocus(dockB)
    XCTAssertNil(coord.dockFocusView)

    let otherA = MessageTextView(metrics: metrics)
    let otherB = MessageTextView(metrics: metrics)
    coord.registerDockOther(otherA)
    coord.registerDockOther(otherB)
    coord.unregisterDockOther(otherA)
    XCTAssertTrue(coord.dockOtherTextView === otherB)
    coord.unregisterDockOther(otherB)
    XCTAssertNil(coord.dockOtherTextView)
  }
}
