import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessWindowFocusAndRoutingTests {
  func testDirectCoordinatorSyncRespectsAllowsActiveFocusDuringNonKeyAndOverlay() throws {
    let env = try makeLiveHarnessWindow(withWorkerAgent: true)
    let (wc, _, _, _, _, _) = (env.wc, env.window, env.tab, env.body, env.stream, env.hub)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }

    let composer = try verifyNonKeyEvacuateResponderStaysNoneUntilBecomeKey(env: env)
    verifyRegisterViewAndInactiveTabRespectAllowsActiveFocus(env: env, composer: composer)
  }

  func testExposedHarnessConfirmGuardArmsOnNonDockReturnsAndDoesNotRestartWhileExposed() throws {
    let env = try makeLiveHarnessWindow(withWorkerAgent: false)
    let (wc, _, _, _, stream, _) = (env.wc, env.window, env.tab, env.body, env.stream, env.hub)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let otherHarnessTab = try openUnconnectedHarnessTab(in: wc, dir: TestScratch.caseDir.path)
    wc.session.select(.tab(env.tab))
    var clock: TimeInterval = 9_000
    stream.inquiryDock.confirmGuard.monotonicNow = { clock }

    try verifyExposedGuardOnComposerReturnsAndSteadyExposure(
      env: env, otherHarnessTab: otherHarnessTab, advanceClock: { clock += $0 })
    try verifyExposedGuardOnSelectionProtectedOtherReturn(
      env: env, advanceClock: { clock += $0 })
    try verifyExposedGuardOnDockOtherReturnsAndSteadyExposure(
      env: env, otherHarnessTab: otherHarnessTab, advanceClock: { clock += $0 })
  }

  func testLanguageSelectConfirmFocusesHarnessTabWhenNotEnteringOnboarding() throws {
    let env = try makeLiveHarnessWindow(withWorkerAgent: false)
    let (wc, window, _, _, stream, _) = (env.wc, env.window, env.tab, env.body, env.stream, env.hub)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let composer = try awaitMountedComposer(stream: stream, window: window)
    window.makeFirstResponder(composer)
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .composer)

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
      "Agent", ["agent": "worker", "prompt": "!permission nonkey-evacuate"])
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

    window.isKey = false
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .none)
    XCTAssertTrue(env.host.ownsKeyRouting, "前提: 非 key 化後も面内焦点で ownsKeyRouting は真")
    try hub.answer(inquiryId: questionInquiry.id, with: .question(answers: ["A"]))
    pumpMain(until: { stream.inquiries.count == 1 }, timeout: Support.timeout)
    flush(window)
    XCTAssertEqual(
      stream.inquiryDock.activeInquiryId, permissionInquiry.id, "質問解消で残る許可問い合わせへ交代する")
    XCTAssertTrue(window.firstResponder === dock, "非 key 中でも実 firstResponder は安全に dock へ退避する")
    XCTAssertEqual(
      stream.focusCoordinator.activeFocus, .none,
      "handleInquirySubtreeChanged の直接 sync でも非 key 中は allowsActiveFocus により .none を保つ")

    try hub.answer(inquiryId: permissionInquiry.id, with: .permission(optionId: "allow"))
    pumpMain(until: { stream.inquiries.isEmpty && !hub.hasRunningTurn }, timeout: Support.timeout)
    XCTAssertTrue(window.firstResponder === composer, "非 key 中の全解消でも実焦点は入力欄へ退避する")
    XCTAssertEqual(
      stream.focusCoordinator.activeFocus, .none,
      "handleInquiriesEmptied の直接 sync でも非 key 中は allowsActiveFocus により .none を保つ")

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

    window.makeFirstResponder(composer)
    window.isKey = false
    stream.focusCoordinator.unregisterComposer(composer)
    stream.focusCoordinator.registerComposer(composer)
    nextTurn()
    XCTAssertEqual(
      stream.focusCoordinator.activeFocus, .none,
      "非 key 中の registerView 非同期 sync は allowsActiveFocus により .none を保つ")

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

    wc.dismissPalette()
    window.makeFirstResponder(composer)
    stream.focusCoordinator.unregisterComposer(composer)
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .none)
    stream.focusCoordinator.registerComposer(composer)
    nextTurn()
    XCTAssertEqual(
      stream.focusCoordinator.activeFocus, .composer,
      "対照: 許可条件下の registerView 非同期経路は .composer へ同期する（これが落ちれば上の非昇格検証も無効）")

    wc.session.select(.tab(wc.current.tabs[0]))
    stream.focusCoordinator.sync(firstResponder: composer)
    XCTAssertEqual(
      stream.focusCoordinator.activeFocus, .none,
      "非前面タブでは直接 sync(firstResponder:) も allowsActiveFocus により .none を保つ")
    wc.session.select(.tab(harnessTab))
  }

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

    let homeIndex = try XCTUnwrap(wc.store.homeIndex)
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

    advanceClock(0.30)
    wc.session.select(.tab(harnessTab))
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
          wc.session.select(.tab(wc.current.tabs[0]))
          wc.session.select(.tab(harnessTab))
        }
      ),
      (
        "別ハーネスタブ切替復帰",
        {
          wc.session.select(.tab(otherHarnessTab))
          XCTAssertTrue(wc.lastExposedHarnessTab === otherHarnessTab)
          wc.session.select(.tab(harnessTab))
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
        "workspace 切替復帰",
        {
          wc.session.switchWorkspace(to: homeIndex)
          wc.session.switchWorkspace(to: 0)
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
    env.host.addSubview(streamOther)
    defer { streamOther.removeFromSuperview() }
    window.makeFirstResponder(streamOther)

    hub.submitHuman("!permission exposed-selection-other")
    let perm = try Support.waitForPermission(
      in: hub, title: "exposed-selection-other", sessionId: "s1")
    _ = try awaitMountedDockFocus(stream: stream, window: window)
    nextTurn()
    XCTAssertTrue(window.firstResponder === streamOther, "前提: ハーネス面内選択で .other 保護中")
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .none)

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
