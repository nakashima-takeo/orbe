import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `⌘⌘` Attention ジャンプ後の確認ドック着地維持（`dismissPalette()` → 次 tick `reconfirmFocusNextTick()`）、
/// 問い合わせ全解消時の入力欄復帰、入力欄焦点中の `⌥↑↓`/`⌃O` と `⌘B` 右シート `OptionHold` 整合、
/// および `u11` 入力挿入公開口（右シートブラウザ焦点譲渡・前置重複防止・非対象面ガード）を守る。
extension HarnessWindowFocusAndRoutingTests {
  /// `⌘⌘` Attention パレットから子セッションの待ち行を選ぶと、対象セッション切替・該当問い合わせ選択・
  /// 確認ドック着地が行われ、パレット閉鎖後の次 tick `reconfirmFocusNextTick()` でも入力欄へ奪い返されない。
  func testAttentionJumpLandsOnInquiryDockAndSurvivesNextTickReconfirm() throws {
    let env = try makeLiveHarnessWindow(withWorkerRole: true)
    let (wc, window, harnessTab, _, stream, hub) = (
      env.wc, env.window, env.tab, env.body, env.stream, env.hub
    )
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    // 背面タブにしてから子セッション s2 の許可待ちを発生させる。
    wc.select(.tab(wc.current.tabs[0]))
    let call = try Support.toolLine(
      "Agent", ["role": "worker", "prompt": "!permission child-attention"])
    hub.submitHuman(call)
    let inq = try Support.waitForPermission(in: hub, title: "child-attention")
    pumpMain(
      until: {
        wc.flushChrome()
        return wc.attentionStore.rows.contains {
          $0.tabId == harnessTab.id && $0.state == "waiting" && $0.inquirySessionId == inq.sessionId
        }
      },
      timeout: Support.timeout, "waiting の Attention 行が立つ")
    let row = try XCTUnwrap(
      wc.attentionStore.rows.first { $0.tabId == harnessTab.id && $0.state == "waiting" })

    // ⌘⌘ Attention パレットを開き、onFocusRow（focusAttentionRow + dismissPalette）を実行する。
    wc.showAttentionPalette()
    XCTAssertEqual(wc.model.overlay, .attentionPalette)
    let palette = try XCTUnwrap(wc.model.attentionPalette)
    palette.onFocusRow?(row)

    // パレット閉鎖後の次 tick（reconfirmFocusNextTick）＋遅延マウントを経ても確認ドックへ着地維持。
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return stream.focusCoordinator.dockFocusView?.window != nil
          && window.firstResponder === stream.focusCoordinator.dockFocusView
      },
      timeout: Support.timeout, "Attention ジャンプ後に確認ドックへ着地する")
    flush(window)
    nextTurn()
    window.contentView?.layoutSubtreeIfNeeded()

    XCTAssertEqual(wc.model.overlay, .none)
    XCTAssertTrue(wc.activeTab === harnessTab)
    XCTAssertEqual(stream.activeDisplayedSessionId, inq.sessionId, "問い合わせ元セッションへ切り替わる")
    XCTAssertEqual(stream.inquiryDock.activeInquiry?.id, inq.id)
    XCTAssertEqual(stream.focusCoordinator.preferredRegion, .inquiryDock)
    XCTAssertTrue(
      window.firstResponder === stream.focusCoordinator.dockFocusView,
      "次 tick の reconfirmFocusNextTick でも確認ドックから入力欄へ奪い返されない")
  }

  /// 確認カードに焦点がある状態で最後の問い合わせが解消されたとき、畳まれていた入力欄の再マウントを待って
  /// 優先焦点と実 `firstResponder` が入力欄へ自動復帰する（`pendingComposerFocus` の遅延着地）仕様を固定する。
  func testInquiryEmptiedReturnsFocusToComposer() throws {
    let env = try makeLiveHarnessWindow(withWorkerRole: false)
    let (wc, window, _, _, stream, hub) = (
      env.wc, env.window, env.tab, env.body, env.stream, env.hub
    )
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    hub.submitHuman("!permission single-perm")
    let inq = try Support.waitForPermission(in: hub, title: "single-perm", sessionId: "s1")
    let dock = try awaitMountedDockFocus(stream: stream, window: window)
    XCTAssertFalse(stream.showsComposerInput, "空の下書きで確認待ちへ入ると入力欄を畳む")
    window.makeFirstResponder(dock)
    XCTAssertEqual(stream.focusCoordinator.preferredRegion, .inquiryDock)
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .dock)

    try hub.answer(inquiryId: inq.id, with: .permission(optionId: "allow"))
    pumpMain(until: { stream.inquiries.isEmpty }, timeout: Support.timeout)
    _ = try awaitComposerLanding(
      stream: stream, window: window, "問い合わせ全解消時は再マウントした入力欄へ実 firstResponder を戻す")
    XCTAssertEqual(
      stream.focusCoordinator.preferredRegion, .composer,
      "問い合わせ全解消時は優先焦点を入力欄へ戻す")
    XCTAssertFalse(stream.focusCoordinator.pendingComposerFocus, "着地後は遅延着地要求を解除する")
  }

  /// 入力欄焦点中でも非変換時の `⌥↑` / `⌥↓` ターンジャンプと `⌃O` 全ログ開閉が動作し、
  /// `⌘B` 右シート表示中の `OptionHold` 透かしとも不整合なく動作する。
  func testComposerFocusedTurnJumpExpandAllAndOptionHoldSheetIntegration() throws {
    let env = try makeLiveHarnessWindow(withWorkerRole: false)
    let (wc, window, _, _, stream, hub) = (
      env.wc, env.window, env.tab, env.body, env.stream, env.hub
    )
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    hub.submitHuman("!say turn-one")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    hub.submitHuman("!say turn-two")
    Support.waitForOutcomes(in: hub, atLeast: 2)
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return stream.displayedTurnAnchorIDs.count >= 2
          && stream.focusCoordinator.composerTextView?.window != nil
      },
      timeout: Support.timeout)

    let composer = try XCTUnwrap(stream.focusCoordinator.composerTextView)
    window.makeFirstResponder(composer)
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .composer)

    let up = String(UnicodeScalar(NSEvent.SpecialKey.upArrow.rawValue)!)
    let down = String(UnicodeScalar(NSEvent.SpecialKey.downArrow.rawValue)!)

    // 入力欄焦点中: ⌥↓ / ⌥↑ ターンジャンプと ⌃O 全ログ開閉が効き、入力欄文字は変化しない。
    deliverKeyDown(.key(down, .option), to: window)
    let firstJump = try XCTUnwrap(stream.sessionStates["s1"]?.scrollRequest)
    deliverKeyDown(.key(up, .option), to: window)
    let secondJump = try XCTUnwrap(stream.sessionStates["s1"]?.scrollRequest)
    XCTAssertGreaterThan(secondJump.serial, firstJump.serial)

    deliverKeyDown(.key("o", .control), to: window)
    XCTAssertTrue(stream.expandAllLogs, "入力欄焦点中でも ⌃O で全ログ開閉できる")
    XCTAssertEqual(composer.string, "", "ショートカットが入力欄へ文字を漏らさない")

    // ⌘B 右シート表示（非焦点）＋ OptionHold 透かし成立中も入力欄焦点を維持しターンジャンプが通る。
    wc.setBrowserMode(.sheet, animated: false, focusingBrowser: false)
    let option = OptionHoldDriver(wc)
    option.hold()
    XCTAssertTrue(wc.browserPeeking)
    XCTAssertTrue(window.firstResponder === composer, "右シート透かし中も入力欄焦点を維持")

    deliverKeyDown(.key(down, .option), to: window)
    let jumpDuringSheet = try XCTUnwrap(stream.sessionStates["s1"]?.scrollRequest)
    XCTAssertGreaterThan(jumpDuringSheet.serial, secondJump.serial)

    option.send([])
    XCTAssertFalse(wc.browserPeeking, "⌥ 解除で透かしが張り付かず解除される")
    XCTAssertTrue(window.firstResponder === composer)
  }

  /// `WindowController.canInsertIntoActiveHarnessComposer` / `insertIntoActiveHarnessComposer(_:)` は
  /// 入力できないハーネス（初回接続中）・全面ブラウザ・他面では `false` を返し、0 ターン目ドラフトでは受け付け、
  /// 右シートブラウザ焦点後のパレット経由挿入でも
  /// `yieldBrowserToUnderlay` により次 tick でハーネス入力欄へ着地し、重複前置を防ぐ。
  func testU11InsertIntoActiveHarnessComposerGuardsAndYieldsRightSheetBrowserFocus() throws {
    let env = try makeLiveHarnessWindow(withWorkerRole: false)
    let (wc, window, harnessTab, _, stream, _) = (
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

    // 1. ガード検証: 端末タブ・エディター・全面ブラウザでは false。
    wc.select(.tab(wc.current.tabs[0]))
    XCTAssertFalse(wc.canInsertIntoActiveHarnessComposer)
    XCTAssertFalse(wc.insertIntoActiveHarnessComposer("/plan "))

    wc.select(.tab(harnessTab))
    wc.toggleEditorFace()
    XCTAssertFalse(wc.canInsertIntoActiveHarnessComposer, "エディター表示中は false")
    XCTAssertFalse(wc.insertIntoActiveHarnessComposer("/plan "))
    wc.toggleEditorFace()

    wc.setBrowserMode(.full, animated: false, focusingBrowser: true)
    XCTAssertFalse(wc.canInsertIntoActiveHarnessComposer, "全面ブラウザ表示中は false")
    XCTAssertFalse(wc.insertIntoActiveHarnessComposer("/plan "))

    // 2. 右シートブラウザ焦点中 → 設定パレット → 挿入 → パレット閉鎖 → 次 tick でハーネス入力欄へ着地。
    wc.setBrowserMode(.sheet, animated: false, focusingBrowser: true)
    XCTAssertTrue(wc.browserWasFocused, "前提: 右シートブラウザへ焦点記憶がある")
    wc.showSettingsPalette()
    XCTAssertTrue(wc.canInsertIntoActiveHarnessComposer, "右シート時は true")
    XCTAssertTrue(wc.insertIntoActiveHarnessComposer("/plan "))
    XCTAssertFalse(wc.browserWasFocused, "yieldBrowserToUnderlay が右シート焦点記憶を下層へ譲る")
    wc.dismissPalette()
    flush(window)
    nextTurn()
    window.contentView?.layoutSubtreeIfNeeded()

    XCTAssertTrue(
      window.firstResponder === composer,
      "パレット閉鎖＋次 tick 再確定後に右シートへ戻らずハーネス入力欄へ着地する")
    XCTAssertEqual(stream.composer.draft, "/plan ")

    // 3. 非空前置・重複前置防止・Undo 可能。
    stream.composer.updateDraftFromUser("調査してください")
    XCTAssertTrue(wc.insertIntoActiveHarnessComposer("/plan "))
    XCTAssertEqual(stream.composer.draft, "/plan 調査してください")
    XCTAssertFalse(stream.composer.programmaticDiscardUndo, "u11 挿入は Undo 可能にする")
    XCTAssertTrue(wc.insertIntoActiveHarnessComposer("/plan "))
    XCTAssertEqual(stream.composer.draft, "/plan 調査してください", "既に前置済みなら重複付与しない")

    // 4. 0 ターン目ドラフトは入力できるため挿入を受け付け、初回接続中は入力できないため false。
    let freshTab = try openUnconnectedHarnessTab(in: wc, dir: TestScratch.caseDir.path)
    let freshBody = try XCTUnwrap(freshTab.harnessBody)
    let freshStream = try XCTUnwrap(freshBody.hostView.streamModel)
    XCTAssertTrue(wc.activeTab === freshTab)
    XCTAssertTrue(wc.canInsertIntoActiveHarnessComposer, "ドラフトでは挿入を受け付ける")
    XCTAssertTrue(wc.insertIntoActiveHarnessComposer("/plan "))
    XCTAssertEqual(freshStream.composer.draft, "/plan ")
    let connectGate = AsyncGate()
    defer { connectGate.release() }
    freshBody.beginConnectTask { _ in Task { _ = await connectGate.wait(resumeOnCancel: true) } }
    XCTAssertFalse(wc.canInsertIntoActiveHarnessComposer, "初回接続中は false")
    XCTAssertFalse(wc.insertIntoActiveHarnessComposer("/plan "))
    freshBody.cancelResumeTask()
  }
}
