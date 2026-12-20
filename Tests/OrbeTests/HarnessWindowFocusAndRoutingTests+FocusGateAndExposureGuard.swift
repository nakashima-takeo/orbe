import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessFocusCoordinator.allowsActiveFocus` による内部直接 `sync(firstResponder:)`（`evacuateResponder`・
/// `registerView` 経路）の `.none` 正規化、`WindowController.syncExposedHarnessConfirmGuard()` による
/// オーバーレイ閉鎖・タブ／面切替での非 `.dock` 復帰（`.composer`・`.dockOther`・選択保護 `.other`）時の
/// 350ms ガード起動と露出継続中の非再起動、および `showLanguageSelect` 確定後（非オンボーディング経路）の
/// `focusSelection()` ＋ `syncActiveHarnessFocus` を守る。
///
/// 壊れると何が起きるか: 非 key ウィンドウやオーバーレイ表示中の背面退避・ビュー登録で `activeFocus` が誤昇格し、
/// 非アクティブ窓のフォーカス枠誤点灯や再進入時 350ms ガード不発を招く。オーバーレイ閉鎖やタブ／エディター／
/// ボード切替で `.composer`・`.dockOther`・選択保護へ戻る際に 350ms ガードが効かず許可・自動許可昇格への
/// クリック透過が起きる。オンボーディングへ進まない言語選択確定後に前面ハーネスタブの焦点が戻らない。
extension HarnessWindowFocusAndRoutingTests {
  /// 非 key ウィンドウ・オーバーレイ表示中・非前面タブ時に、`HarnessFocusCoordinator` 内部の直接
  /// `sync(firstResponder:)`（`evacuateResponder` / `registerView` 経路）が走っても `allowsActiveFocus` に
  /// より `.none` へ正規化され、前面・key・オーバーレイなしのときのみ昇格する。
  func testDirectCoordinatorSyncRespectsAllowsActiveFocusDuringNonKeyAndOverlay() throws {
    let env = try makeLiveHarnessWindow(withWorkerRole: true)
    let (wc, _, _, _, _, _) = (env.wc, env.window, env.tab, env.body, env.stream, env.hub)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    let composer = try verifyNonKeyEvacuateResponderStaysNoneUntilBecomeKey(env: env)
    verifyRegisterViewAndInactiveTabRespectAllowsActiveFocus(env: env, composer: composer)
  }

  /// オーバーレイ閉鎖・タブ切替（端末タブ／別ハーネスタブ直接切替）・面切替（エディター `⌘E`・ボード）で
  /// `.composer`・選択保護 `.other`・`.dockOther` へ復帰する非露出→露出遷移でも `syncExposedHarnessConfirmGuard()` が
  /// 350ms ガードを起動し、露出状態のまま継続する再選択・再描画ではガードを再起動しない。
  func testExposedHarnessConfirmGuardArmsOnNonDockReturnsAndDoesNotRestartWhileExposed() throws {
    let env = try makeLiveHarnessWindow(withWorkerRole: false)
    let (wc, _, _, _, stream, _) = (env.wc, env.window, env.tab, env.body, env.stream, env.hub)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let otherHarnessTab = try openUnconnectedHarnessTab(in: wc, dir: TestScratch.caseDir.path)
    wc.select(.tab(env.tab))
    var clock: TimeInterval = 9_000
    stream.inquiryDock.monotonicNow = { clock }

    try verifyExposedGuardOnComposerReturnsAndSteadyExposure(
      env: env, otherHarnessTab: otherHarnessTab, advanceClock: { clock += $0 })
    try verifyExposedGuardOnSelectionProtectedOtherReturn(
      env: env, advanceClock: { clock += $0 })
    try verifyExposedGuardOnDockOtherReturnsAndSteadyExposure(
      env: env, otherHarnessTab: otherHarnessTab, advanceClock: { clock += $0 })
  }

  /// `showLanguageSelect(then:)` 確定後にオンボーディングへ進まない経路（`overlay == .none` のまま）で
  /// `focusSelection()` と `syncActiveHarnessFocus` が実行され、オンボーディングへ進む経路では焦点を奪わない。
  func testLanguageSelectConfirmFocusesHarnessTabWhenNotEnteringOnboarding() throws {
    let env = try makeLiveHarnessWindow(withWorkerRole: false)
    let (wc, window, _, _, stream, _) = (env.wc, env.window, env.tab, env.body, env.stream, env.hub)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let composer = try awaitMountedComposer(stream: stream, window: window)
    window.makeFirstResponder(composer)
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .composer)

    // 1. オンボーディングへ進まない経路: 確定直後に focusSelection() と syncActiveHarnessFocus が走る。
    wc.showLanguageSelect {}
    XCTAssertEqual(wc.model.overlay, .languageSelect)
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .none)
    window.makeFirstResponder(window.contentView)
    XCTAssertFalse(window.firstResponder === composer, "前提: 言語選択表示中は入力欄に焦点がない")

    try XCTUnwrap(wc.model.languageSelect).activate()
    XCTAssertEqual(wc.model.overlay, .none)
    XCTAssertTrue(
      window.firstResponder === composer,
      "オンボーディングへ進まない言語確定で focusSelection() が前面ハーネス入力欄へ焦点を戻す")
    XCTAssertEqual(
      stream.focusCoordinator.activeFocus, .composer,
      "オンボーディングへ進まない言語確定で syncActiveHarnessFocus が activeFocus を復帰させる")
    nextTurn()
    XCTAssertTrue(window.firstResponder === composer, "次 tick 再確定後も入力欄の焦点を維持する")
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .composer)

    // 2. 対照（オンボーディングへ進む経路）: 新オーバーレイから焦点を奪わず activeFocus は .none を保つ。
    wc.showLanguageSelect { wc.model.overlay = .onboarding }
    window.makeFirstResponder(window.contentView)
    try XCTUnwrap(wc.model.languageSelect).activate()
    XCTAssertEqual(wc.model.overlay, .onboarding)
    XCTAssertFalse(window.firstResponder === composer, "オンボーディングへ進む経路では入力欄へ焦点を奪わない")
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .none)
    nextTurn()
    XCTAssertFalse(window.firstResponder === composer)
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .none)
    wc.model.overlay = .none
  }

  // MARK: - Direct Sync Gate Helpers

  private func verifyNonKeyEvacuateResponderStaysNoneUntilBecomeKey(
    env: LiveHarnessWindow
  ) throws -> MessageTextView {
    let (window, body, stream, hub) = (env.window, env.body, env.stream, env.hub)
    let composer = try awaitMountedComposer(stream: stream, window: window)
    stream.composer.updateDraftFromUser("保持")
    composer.string = "保持"
    window.makeFirstResponder(composer)

    let askLine = try makeSingleChoiceAskLine(question: "非 key 退避")
    let permLine = try Support.toolLine(
      "Agent", ["role": "worker", "prompt": "!permission nonkey-evacuate"])
    hub.submitHuman("\(askLine)\n\(permLine)")
    pumpMain(until: { stream.inquiries.count == 2 }, timeout: Support.timeout)
    let questionInquiry = try XCTUnwrap(stream.inquiries.first { !$0.isPermission })
    let permissionInquiry = try XCTUnwrap(stream.inquiries.first { $0.isPermission })
    if stream.inquiryDock.activeInquiryId != questionInquiry.id {
      stream.inquiryDock.selectInquiry(forSession: questionInquiry.sessionId)
    }
    XCTAssertEqual(stream.inquiryDock.activeInquiryId, questionInquiry.id, "前提: 質問を表示する")
    let dock = try awaitMountedDockFocus(stream: stream, window: window)
    stream.inquiryDock.selectSingleOption(at: 1, focusOtherIfSelected: false)
    let dockOther = try awaitMountedDockOther(stream: stream, window: window)
    window.makeFirstResponder(dockOther)
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .dockOther)

    // 1. 非 key 中に ownsKeyRouting == true のまま質問解消で次問い合わせへ交代 →
    //    handleInquirySubtreeChanged の evacuateResponder(to: dock)。
    window.isKey = false
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .none)
    XCTAssertTrue(body.hostView.ownsKeyRouting, "前提: 非 key 化後も面内焦点で ownsKeyRouting は真")
    try hub.answer(inquiryId: questionInquiry.id, with: .question(answers: ["A"]))
    pumpMain(until: { stream.inquiries.count == 1 }, timeout: Support.timeout)
    flush(window)
    XCTAssertEqual(
      stream.inquiryDock.activeInquiryId, permissionInquiry.id, "質問解消で残る許可問い合わせへ交代する")
    XCTAssertTrue(window.firstResponder === dock, "非 key 中でも実 firstResponder は安全に dock へ退避する")
    XCTAssertEqual(
      stream.focusCoordinator.activeFocus, .none,
      "handleInquirySubtreeChanged の直接 sync でも非 key 中は allowsActiveFocus により .none を保つ")

    // 2. 非 key 中の問い合わせ全解消 → handleInquiriesEmptied の evacuateResponder(to: composer)。
    try hub.answer(inquiryId: permissionInquiry.id, with: .permission(optionId: "allow"))
    pumpMain(until: { stream.inquiries.isEmpty && !hub.hasRunningTurn }, timeout: Support.timeout)
    XCTAssertTrue(window.firstResponder === composer, "非 key 中の全解消でも実焦点は入力欄へ退避する")
    XCTAssertEqual(
      stream.focusCoordinator.activeFocus, .none,
      "handleInquiriesEmptied の直接 sync でも非 key 中は allowsActiveFocus により .none を保つ")

    // 対照: key 復帰で初めて .composer へ昇格する。
    window.isKey = true
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .composer)
    stream.composer.updateDraftFromUser("")
    composer.string = ""
    return composer
  }

  private func verifyRegisterViewAndInactiveTabRespectAllowsActiveFocus(
    env: LiveHarnessWindow,
    composer: MessageTextView
  ) {
    let (wc, window, harnessTab, stream) = (env.wc, env.window, env.tab, env.stream)

    // 1. 非 key 中の registerView 非同期 sync は .none を保つ。
    window.makeFirstResponder(composer)
    window.isKey = false
    stream.focusCoordinator.unregisterComposer(composer)
    stream.focusCoordinator.registerComposer(composer)
    nextTurn()
    XCTAssertEqual(
      stream.focusCoordinator.activeFocus, .none,
      "非 key 中の registerView 非同期 sync は allowsActiveFocus により .none を保つ")

    // 2. 非テキスト系オーバーレイ表示中の registerView 非同期 sync も .none を保つ。
    window.isKey = true
    wc.showHarnessUsagePopover(for: harnessTab)
    XCTAssertTrue(window.firstResponder === composer, "前提: Usage 開中は旧 composer が残る")
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .none)
    stream.focusCoordinator.unregisterComposer(composer)
    stream.focusCoordinator.registerComposer(composer)
    nextTurn()
    XCTAssertEqual(
      stream.focusCoordinator.activeFocus, .none,
      "オーバーレイ表示中の registerView 非同期 sync も allowsActiveFocus により .none を保つ")

    // 3. 対照: key・オーバーレイなし・前面タブで同じ registerView 経路を通すと同期的に .composer へ戻る。
    wc.dismissPalette()
    window.makeFirstResponder(composer)
    stream.focusCoordinator.unregisterComposer(composer)
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .none)
    stream.focusCoordinator.registerComposer(composer)
    nextTurn()
    XCTAssertEqual(
      stream.focusCoordinator.activeFocus, .composer,
      "対照: 許可条件下の registerView 非同期経路は .composer へ同期する（これが落ちれば上の非昇格検証も無効）")

    // 4. 非前面タブ（別タブ選択中）での直接 sync も .none へ正規化される。
    wc.select(.tab(wc.current.tabs[0]))
    stream.focusCoordinator.sync(firstResponder: composer)
    XCTAssertEqual(
      stream.focusCoordinator.activeFocus, .none,
      "非前面タブでは直接 sync(firstResponder:) も allowsActiveFocus により .none を保つ")
    wc.select(.tab(harnessTab))
  }

  // MARK: - Exposure Confirm Guard Helpers

  private func verifyExposedGuardOnComposerReturnsAndSteadyExposure(
    env: LiveHarnessWindow,
    otherHarnessTab: WorkspaceTab,
    advanceClock: (TimeInterval) -> Void
  ) throws {
    let (wc, window, harnessTab, stream, hub) = (env.wc, env.window, env.tab, env.stream, env.hub)
    let composer = try awaitMountedComposer(stream: stream, window: window)
    stream.composer.updateDraftFromUser("下書き維持")
    composer.string = "下書き維持"
    window.makeFirstResponder(composer)

    hub.submitHuman("!permission exposed-composer-returns")
    let perm = try Support.waitForPermission(
      in: hub, title: "exposed-composer-returns", sessionId: "s1")
    _ = try awaitMountedDockFocus(stream: stream, window: window)
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .composer)

    let homeIndex = try XCTUnwrap(wc.store.homeIndex, "前提: Home ワークスペースがボードを持つ")
    for (label, transition) in makeExposureReturnTransitions(
      wc: wc, harnessTab: harnessTab, otherHarnessTab: otherHarnessTab, homeIndex: homeIndex)
    {
      advanceClock(1.0)
      transition()
      XCTAssertEqual(stream.focusCoordinator.activeFocus, .composer, "\(label): .composer へ復帰")
      advanceClock(0.10)
      assertPermissionClickAndElevateGuarded(
        stream: stream, hub: hub, inquiryId: perm.id, label: "\(label) (.composer 復帰)")
    }

    // 露出継続中の同一タブ再選択・renderSelection では 350ms ガードを再起動しない。
    advanceClock(0.30)
    wc.select(.tab(harnessTab))
    wc.renderSelection()
    stream.inquiryDock.submitPermissionFromClick(inquiryId: perm.id, optionId: "allow")
    pumpMain(
      until: { stream.inquiries.isEmpty && !hub.hasRunningTurn }, timeout: Support.timeout,
      "露出継続中の再選択・再描画は 350ms ガードを再起動せず即承認できる")
    stream.composer.updateDraftFromUser("")
    composer.string = ""
    _ = try awaitComposerLanding(stream: stream, window: window, "次検証前に入力欄へ戻る")
  }

  private func makeExposureReturnTransitions(
    wc: WindowController,
    harnessTab: WorkspaceTab,
    otherHarnessTab: WorkspaceTab,
    homeIndex: Int
  ) -> [(String, () -> Void)] {
    [
      (
        "オーバーレイ閉鎖",
        {
          wc.showHarnessUsagePopover(for: harnessTab)
          wc.dismissPalette()
        }
      ),
      (
        "端末タブ切替復帰",
        {
          wc.select(.tab(wc.current.tabs[0]))
          wc.select(.tab(harnessTab))
        }
      ),
      (
        "別ハーネスタブ切替復帰",
        {
          wc.select(.tab(otherHarnessTab))
          XCTAssertTrue(wc.lastExposedHarnessTab === otherHarnessTab)
          wc.select(.tab(harnessTab))
        }
      ),
      (
        "エディター面切替復帰",
        {
          wc.toggleEditorFace()
          XCTAssertTrue(wc.editorShownTab === harnessTab)
          wc.toggleEditorFace()
          XCTAssertNil(wc.editorShownTab)
        }
      ),
      (
        "ボード面切替復帰",
        {
          wc.select(.board, inWorkspaceAt: homeIndex)
          wc.select(.tab(harnessTab), inWorkspaceAt: 0)
        }
      ),
    ]
  }

  private func assertPermissionClickAndElevateGuarded(
    stream: HarnessStreamModel,
    hub: HarnessHub,
    inquiryId: String,
    label: String
  ) {
    stream.inquiryDock.submitPermissionFromClick(inquiryId: inquiryId, optionId: "allow")
    stream.inquiryDock.elevateToNoConfirmationFromClick(inquiryId: inquiryId)
    XCTAssertTrue(
      hub.inquiries.contains { $0.id == inquiryId },
      "\(label) で 350ms ガードが許可クリック透過を抑止する")
    XCTAssertFalse(
      stream.inquiryDock.isElevatingApprovalPolicy,
      "\(label) で 350ms ガードが自動許可昇格クリックを抑止する")
  }

  private func verifyExposedGuardOnSelectionProtectedOtherReturn(
    env: LiveHarnessWindow,
    advanceClock: (TimeInterval) -> Void
  ) throws {
    let (wc, window, harnessTab, body, stream, hub) = (
      env.wc, env.window, env.tab, env.body, env.stream, env.hub
    )
    let streamOther = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 40))
    streamOther.string = "selected text"
    streamOther.setSelectedRange(NSRange(location: 0, length: 5))
    body.hostView.addSubview(streamOther)
    defer { streamOther.removeFromSuperview() }
    window.makeFirstResponder(streamOther)

    hub.submitHuman("!permission exposed-selection-other")
    let perm = try Support.waitForPermission(
      in: hub, title: "exposed-selection-other", sessionId: "s1")
    _ = try awaitMountedDockFocus(stream: stream, window: window)
    nextTurn()
    XCTAssertTrue(window.firstResponder === streamOther, "前提: ハーネス面内選択で .other 保護中")
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .none)

    // オーバーレイ閉鎖で選択保護により .dock 進入せず .none のままでも 350ms ガードが起動する。
    advanceClock(1.0)
    wc.showHarnessUsagePopover(for: harnessTab)
    wc.dismissPalette()
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .none, "選択保護のため .dock へ進入しない")
    advanceClock(0.10)
    assertPermissionClickAndElevateGuarded(
      stream: stream, hub: hub, inquiryId: perm.id, label: "選択保護 .other 復帰（オーバーレイ閉鎖）")

    advanceClock(0.30)
    stream.inquiryDock.submitPermissionFromClick(inquiryId: perm.id, optionId: "allow")
    pumpMain(
      until: { stream.inquiries.isEmpty && !hub.hasRunningTurn }, timeout: Support.timeout,
      "350ms 経過後はクリックで即承認できる")
    _ = try awaitComposerLanding(stream: stream, window: window, "次検証前に入力欄へ戻る")
  }

  private func verifyExposedGuardOnDockOtherReturnsAndSteadyExposure(
    env: LiveHarnessWindow,
    otherHarnessTab: WorkspaceTab,
    advanceClock: (TimeInterval) -> Void
  ) throws {
    let (wc, window, harnessTab, stream, hub) = (env.wc, env.window, env.tab, env.stream, env.hub)
    hub.submitHuman(try makeSingleChoiceAskLine(question: "自由入力復帰"))
    pumpMain(until: { stream.inquiries.count == 1 }, timeout: Support.timeout)
    let inquiryId = try XCTUnwrap(stream.inquiryDock.activeInquiryId)
    stream.inquiryDock.selectSingleOption(at: 1, focusOtherIfSelected: false)
    stream.inquiryDock.updateOtherText("途中入力", inquiryId: inquiryId, questionIndex: 0)
    let dockOther = try awaitMountedDockOther(stream: stream, window: window)
    window.makeFirstResponder(dockOther)
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .dockOther)

    let homeIndex = try XCTUnwrap(wc.store.homeIndex)
    for (label, transition) in makeExposureReturnTransitions(
      wc: wc, harnessTab: harnessTab, otherHarnessTab: otherHarnessTab, homeIndex: homeIndex)
    {
      advanceClock(1.0)
      transition()
      XCTAssertEqual(stream.focusCoordinator.activeFocus, .dockOther, "\(label): .dockOther へ復帰")
      advanceClock(0.10)
      stream.inquiryDock.handleOtherTextCommit(inquiryId: inquiryId)
      stream.inquiryDock.triggerPrimaryQuestionButton(inquiryId: inquiryId)
      XCTAssertTrue(
        hub.inquiries.contains { $0.id == inquiryId },
        "\(label) で .dockOther へ復帰しても 350ms ガードがその他確定・主ボタン送信を抑止する")
    }

    advanceClock(0.30)
    wc.renderSelection()
    stream.inquiryDock.handleOtherTextCommit(inquiryId: inquiryId)
    pumpMain(
      until: { hub.inquiries.isEmpty }, timeout: Support.timeout,
      "露出継続中の renderSelection は再起動せず即確定できる")
  }
}
