import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessWindowFocusAndRoutingTests {
  func testOutsideHarnessTextSelectionDoesNotAbortAutoDockLandingOrFocusRestore() throws {
    let env = try makeLiveHarnessWindow(withWorkerAgent: false)
    let (wc, _, _, _, _, _) = (env.wc, env.window, env.tab, env.body, env.stream, env.hub)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }

    try verifyTabRenameSelectionDoesNotAbortPendingAutoDockLanding(env: env)
    try verifyFocusRestoreIgnoresOutsideSelectionButProtectsInsideSelection(env: env)
  }

  func testNonTextOverlayDismissPreservesPendingLandingComposerFocusAndAttentionPreferredRegion()
    throws
  {
    let env = try makeLiveHarnessWindow(withWorkerAgent: true)
    let (wc, _, _, _, _, _) = (env.wc, env.window, env.tab, env.body, env.stream, env.hub)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }

    let dock = try verifyApprovalPolicyDismissPreservesPendingAutoDockLanding(env: env)
    let (draftDock, minimalComposer) = try verifyUsageDismissPreservesPendingComposerFocus(
      env: env, dock: dock)
    try verifySameTabAttentionJumpPreservesInquiryDockOverDraftComposer(
      env: env, dock: draftDock, minimalComposer: minimalComposer)
  }

  func testKeyWindowResignAndBecomeKeyArms350msConfirmGuardOnBackgroundArrivalAndReturn() throws {
    let env = try makeLiveHarnessWindow(withWorkerAgent: false)
    let (wc, _, _, _, stream, _) = (env.wc, env.window, env.tab, env.body, env.stream, env.hub)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    var clock: TimeInterval = 8_000
    stream.inquiryDock.confirmGuard.monotonicNow = { clock }

    try verifyNonKeyBackgroundArrivalReArmsGuardOnBecomeKey(
      env: env, advanceClock: { clock += $0 })
    try verifyBecomeKeyArmsClickThroughGuardEvenWhenComposerFocused(
      env: env, advanceClock: { clock += $0 })
  }

  private func verifyTabRenameSelectionDoesNotAbortPendingAutoDockLanding(
    env: LiveHarnessWindow
  ) throws {
    let (wc, window, _, body, stream, _) = (
      env.wc, env.window, env.tab, env.body, env.stream, env.hub
    )
    _ = try awaitMountedComposer(stream: stream, window: window)

    let renameEditor = try beginTabRenameWithSelection(wc: wc, window: window, host: env.host)
    let syncPerm = HarnessInquiry(
      id: "outside-rename-pending", sessionId: "s1",
      kind: .permission(
        HarnessPermissionInquiry(
          toolCallId: "tc-outside-rename", title: "outside-rename-pending",
          options: [HarnessACPPermissionOption(optionId: "allow", name: "Allow", kind: .allowOnce)])
      ))
    stream.inquiries = [syncPerm]
    stream.syncRuntimeSnapshot()
    XCTAssertNil(
      stream.focusCoordinator.dockFocusView,
      "前提: 同期到着時点では確認ドック未マウントで pendingAutoDockLanding 維持が不可欠")
    XCTAssertTrue(
      stream.focusCoordinator.pendingAutoDockLanding,
      "ハーネス面外の改名選択中に 0→1 到着しても pendingAutoDockLanding が立つ")
    XCTAssertTrue(window.firstResponder === renameEditor, "改名中の確認到着で改名欄の焦点を奪わない")

    wc.statusModel.onCancelRename()
    XCTAssertTrue(
      stream.focusCoordinator.pendingAutoDockLanding,
      "ハーネス面外の改名選択終了時に pendingAutoDockLanding を誤破棄せず保留を維持する")
    XCTAssertTrue(
      window.firstResponder === env.host,
      "確認ドック未マウント時は hostView へ着地して遅延着地を待つ")

    let dock = try awaitMountedDockFocus(stream: stream, window: window)
    pumpMain(
      until: { window.firstResponder === dock },
      timeout: Support.timeout,
      "遅延マウントした確認カードへ pendingAutoDockLanding で自動着地する")
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .dock)
    XCTAssertFalse(stream.focusCoordinator.pendingAutoDockLanding)

    stream.inquiries = []
    stream.syncRuntimeSnapshot()
    _ = try awaitComposerLanding(stream: stream, window: window, "同期シナリオ解消後に入力欄へ戻る")
  }

  private func verifyFocusRestoreIgnoresOutsideSelectionButProtectsInsideSelection(
    env: LiveHarnessWindow
  ) throws {
    let (wc, window, _, body, stream, hub) = (
      env.wc, env.window, env.tab, env.body, env.stream, env.hub
    )
    let streamOther = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 40))
    streamOther.string = "inside stream selection"
    streamOther.setSelectedRange(NSRange(location: 0, length: 6))
    env.host.addSubview(streamOther)
    defer { streamOther.removeFromSuperview() }

    window.makeFirstResponder(streamOther)
    hub.submitHuman("!permission restore-selection-contrast")
    let second = try Support.waitForPermission(
      in: hub, title: "restore-selection-contrast", sessionId: "s1")
    let dock = try awaitMountedDockFocus(stream: stream, window: window)
    nextTurn()
    XCTAssertTrue(window.firstResponder === streamOther, "対照: ハーネス面内の選択中は自動着地を抑止する")
    XCTAssertEqual(stream.focusCoordinator.preferredRegion, .composer)
    XCTAssertNil(
      stream.resolveFocusTarget(),
      "対照: ハーネス面内に非空選択がある間は resolveFocusTarget も確認カードへ着地させない")

    _ = try beginTabRenameWithSelection(wc: wc, window: window, host: env.host)
    wc.statusModel.onCancelRename()
    XCTAssertTrue(
      window.firstResponder === dock,
      "通常復帰（resolveFocusTarget）でもハーネス面外の選択を誤認せず確認カードへ着地する")

    try hub.answer(inquiryId: second.id, with: .permission(optionId: "allow"))
    pumpMain(until: { stream.inquiries.isEmpty }, timeout: Support.timeout)
  }

  private func beginTabRenameWithSelection(
    wc: WindowController,
    window: OrbeWindowFake,
    host: HarnessTabHostView
  ) throws -> NSTextView {
    wc.beginTabRename()
    pumpMain(
      until: { window.firstResponder is NSTextView && !host.focusIsInside },
      timeout: Support.timeout, "タブ改名欄へ焦点が移る")
    let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
    if editor.selectedRange().length == 0 {
      editor.selectAll(nil)
    }
    XCTAssertFalse(host.focusIsInside, "前提: 改名欄はハーネス面外にある")
    XCTAssertTrue(
      HarnessFocusCoordinator.hasActiveTextSelection(editor), "前提: 改名欄に非空選択がある")
    return editor
  }

  private func verifyApprovalPolicyDismissPreservesPendingAutoDockLanding(
    env: LiveHarnessWindow
  ) throws -> HarnessInquiryFocusView {
    let (wc, window, harnessTab, _, stream, hub) = (
      env.wc, env.window, env.tab, env.body, env.stream, env.hub
    )
    let composer = try awaitMountedComposer(stream: stream, window: window)
    window.makeFirstResponder(composer)

    wc.showHarnessApprovalPolicyPalette(for: harnessTab)
    XCTAssertEqual(wc.model.overlay, .harnessApprovalPolicyPalette)
    XCTAssertTrue(window.firstResponder === composer, "前提: 非テキスト系オーバーレイ中は旧 composer が残る")

    let syncPerm = HarnessInquiry(
      id: "overlay-pending-dock", sessionId: "s1",
      kind: .permission(
        HarnessPermissionInquiry(
          toolCallId: "tc-overlay", title: "overlay-pending-dock",
          options: [HarnessACPPermissionOption(optionId: "allow", name: "Allow", kind: .allowOnce)])
      ))
    stream.inquiries = [syncPerm]
    stream.syncRuntimeSnapshot()
    XCTAssertEqual(wc.model.overlay, .none, "確認到着で承認ポリシーポップオーバーが自動閉鎖する")
    XCTAssertNil(
      stream.focusCoordinator.dockFocusView,
      "前提: 閉鎖時点では確認ドック未マウントのため pendingAutoDockLanding 維持が不可欠")
    nextTurn()

    let syncDock = try awaitMountedDockFocus(stream: stream, window: window)
    pumpMain(
      until: { window.firstResponder === syncDock },
      timeout: Support.timeout,
      "非テキスト系オーバーレイ閉鎖で旧 composer による pendingAutoDockLanding 破壊が起きず確認カードへ着地する")

    stream.inquiries = []
    stream.syncRuntimeSnapshot()
    _ = try awaitComposerLanding(stream: stream, window: window, "同期シナリオを閉じて入力欄へ戻る")
    hub.submitHuman("!permission overlay-usage-and-attention")
    _ = try Support.waitForPermission(
      in: hub, title: "overlay-usage-and-attention", sessionId: "s1")
    let dock = try awaitMountedDockFocus(stream: stream, window: window)
    pumpMain(until: { window.firstResponder === dock }, timeout: Support.timeout)
    return dock
  }

  private func verifyUsageDismissPreservesPendingComposerFocus(
    env: LiveHarnessWindow,
    dock: HarnessInquiryFocusView
  ) throws -> (dock: HarnessInquiryFocusView, minimalComposer: MessageTextView) {
    let (wc, window, harnessTab, _, stream, hub) = (
      env.wc, env.window, env.tab, env.body, env.stream, env.hub
    )
    XCTAssertTrue(window.firstResponder === dock)
    XCTAssertFalse(stream.showsComposerInput)
    let activeId = try XCTUnwrap(stream.inquiryDock.activeInquiryId)

    wc.showHarnessUsagePopover(for: harnessTab)
    XCTAssertEqual(wc.model.overlay, .harnessUsagePopover)
    XCTAssertTrue(window.firstResponder === dock, "前提: Usage ポップオーバー中は旧 dock が残る")

    try hub.answer(inquiryId: activeId, with: .permission(optionId: "allow"))
    pumpMain(until: { stream.inquiries.isEmpty }, timeout: Support.timeout)
    wc.dismissPalette()
    let composer = try awaitComposerLanding(
      stream: stream, window: window,
      "Usage ポップオーバー閉鎖で旧 dock に pendingComposerFocus を上書きされず入力欄へ着地する")
    flush(window)
    nextTurn()
    XCTAssertTrue(window.firstResponder === composer, "次 tick 再確定後も入力欄に留まる")

    stream.composer.updateDraftFromUser("/plan ")
    hub.submitHuman("!permission overlay-attention-with-draft")
    _ = try Support.waitForPermission(
      in: hub, title: "overlay-attention-with-draft", sessionId: "s1")
    let draftDock = try awaitMountedDockFocus(stream: stream, window: window)
    let minimalComposer = try awaitMountedComposer(stream: stream, window: window)
    XCTAssertTrue(stream.showsComposerInput)
    XCTAssertTrue(window.firstResponder === minimalComposer)
    XCTAssertEqual(stream.composer.draft, "/plan ")
    return (draftDock, minimalComposer)
  }

  private func verifySameTabAttentionJumpPreservesInquiryDockOverDraftComposer(
    env: LiveHarnessWindow,
    dock: HarnessInquiryFocusView,
    minimalComposer: MessageTextView
  ) throws {
    let (wc, window, harnessTab, _, stream, hub) = (
      env.wc, env.window, env.tab, env.body, env.stream, env.hub
    )
    pumpMain(
      until: {
        wc.session.attention.refresh()
        return wc.attentionStore.rows.contains {
          $0.source == .tab(harnessTab.id) && $0.state == "waiting"
        }
      },
      timeout: Support.timeout, "同一ハーネスタブの waiting Attention 行が立つ")
    let row = try XCTUnwrap(
      wc.attentionStore.rows.first { $0.source == .tab(harnessTab.id) && $0.state == "waiting" })

    XCTAssertTrue(window.firstResponder === minimalComposer)
    wc.showAttentionPalette()
    XCTAssertEqual(wc.model.overlay, .attentionPalette)
    XCTAssertTrue(window.firstResponder === minimalComposer, "前提: Attention 開中は旧最小入力欄が残る")

    let palette = try XCTUnwrap(wc.model.attentionPalette)
    palette.onFocusRow?(row)
    flush(window)
    nextTurn()
    window.contentView?.layoutSubtreeIfNeeded()

    XCTAssertEqual(wc.model.overlay, .none)
    XCTAssertEqual(stream.focusCoordinator.preferredRegion, .inquiryDock)
    XCTAssertTrue(
      window.firstResponder === dock,
      "下書きあり同一タブからの Attention ジャンプで旧 composer に戻されず確認カードへ着地する")
    XCTAssertEqual(stream.composer.draft, "/plan ", "下書きは維持する")

    let activeId = try XCTUnwrap(stream.inquiryDock.activeInquiryId)
    try hub.answer(inquiryId: activeId, with: .permission(optionId: "allow"))
    pumpMain(until: { stream.inquiries.isEmpty }, timeout: Support.timeout)
  }

  private func verifyNonKeyBackgroundArrivalReArmsGuardOnBecomeKey(
    env: LiveHarnessWindow,
    advanceClock: (TimeInterval) -> Void
  ) throws {
    let (wc, window, harnessTab, _, stream, hub) = (
      env.wc, env.window, env.tab, env.body, env.stream, env.hub
    )
    window.makeFirstResponder(try awaitMountedComposer(stream: stream, window: window))
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .composer)

    window.isKey = false
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .none, "非 key 化で activeFocus を .none へ落とす")
    hub.submitHuman("!permission nonkey-arrival")
    let first = try Support.waitForPermission(in: hub, title: "nonkey-arrival", sessionId: "s1")
    let dock = try awaitMountedDockFocus(stream: stream, window: window)
    pumpMain(until: { window.firstResponder === dock }, timeout: Support.timeout)
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .none, "非 key 中は .dock 扱いにならない")
    advanceClock(1.0)

    wc.showHarnessUsagePopover(for: harnessTab)
    window.isKey = true
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .none, "オーバーレイ開中の key 復帰は .none 維持")
    window.isKey = false
    wc.dismissPalette()
    advanceClock(1.0)

    window.isKey = true
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .dock)
    advanceClock(0.10)
    deliverKeyDown(NSEvent.key("\r", []), to: window)
    deliverKeyDown(NSEvent.key("\u{1b}", []), to: window)
    stream.inquiryDock.submitPermissionFromClick(inquiryId: first.id, optionId: "allow")
    XCTAssertTrue(
      hub.inquiries.contains { $0.id == first.id },
      "非 key 背面到着後の前面復帰直後 350ms 以内の Enter / Esc / クリックを抑止する")

    advanceClock(0.30)
    deliverKeyDown(NSEvent.key("\r", []), to: window)
    pumpMain(until: { stream.inquiries.isEmpty }, timeout: Support.timeout, "350ms 経過後の Enter で承認")
    _ = try awaitComposerLanding(stream: stream, window: window, "承認後に入力欄へ戻る")
  }

  private func verifyBecomeKeyArmsClickThroughGuardEvenWhenComposerFocused(
    env: LiveHarnessWindow,
    advanceClock: (TimeInterval) -> Void
  ) throws {
    let (window, stream, hub) = (env.window, env.stream, env.hub)
    let composer = try awaitMountedComposer(stream: stream, window: window)
    stream.composer.updateDraftFromUser("作業中")
    composer.string = "作業中"
    window.makeFirstResponder(composer)

    hub.submitHuman("!permission become-key-clickthrough")
    let second = try Support.waitForPermission(
      in: hub, title: "become-key-clickthrough", sessionId: "s1")
    _ = try awaitMountedDockFocus(stream: stream, window: window)
    XCTAssertTrue(window.firstResponder === composer, "前提: 下書きありで最小入力欄に焦点が残る")

    advanceClock(1.0)
    window.isKey = false
    advanceClock(1.0)
    window.isKey = true
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .composer)

    advanceClock(0.10)
    stream.inquiryDock.submitPermissionFromClick(inquiryId: second.id, optionId: "allow")
    stream.inquiryDock.elevateToNoConfirmationFromClick(inquiryId: second.id)
    XCTAssertTrue(
      hub.inquiries.contains { $0.id == second.id },
      "最小入力欄焦点中でも前面復帰直後 350ms の許可クリック透過を抑止する")
    XCTAssertFalse(
      stream.inquiryDock.isElevatingApprovalPolicy,
      "最小入力欄焦点中でも前面復帰直後 350ms の自動許可昇格クリックを抑止する")

    advanceClock(0.30)
    stream.inquiryDock.submitPermissionFromClick(inquiryId: second.id, optionId: "allow")
    pumpMain(
      until: { hub.inquiries.isEmpty }, timeout: Support.timeout, "350ms 経過後のクリックで承認する")
  }
}
