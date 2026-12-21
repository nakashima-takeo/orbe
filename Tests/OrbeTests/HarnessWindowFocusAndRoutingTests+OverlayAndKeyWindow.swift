import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ハーネス面外（`!hostView.focusIsInside`）テキスト選択に対する自動着地・復帰の非誤認（面内選択保護との対照）、
/// 非テキスト系オーバーレイ（承認ポリシー・Usage・Attention）閉鎖時の旧 `firstResponder` 非破壊同期、
/// およびウィンドウ非 key → key 復帰（背面 0→1 到着・確認待ち中の前面復帰）での 350ms ガード再起動を守る。
///
/// 壊れると何が起きるか。タブ改名終了やオーバーレイ閉鎖でハーネス面へ戻った際に確認カードが `hostView` 落ちや
/// 誤着地を起こしキー操作不能になる。別アプリ滞在中に届いた許可要求や復帰直後の `Enter`・クリック透過で
/// 350ms ガードが効かず未確認の承認・昇格が発火する。
extension HarnessWindowFocusAndRoutingTests {
  /// タブ改名（`⌘R`）などハーネス面外（`!hostView.focusIsInside`）に非空のテキスト選択がある状態で
  /// 確認到着・改名終了・通常復帰しても `pendingAutoDockLanding` と `resolveFocusTarget` が誤破棄されず
  /// 確認カードへ着地する（ハーネス面内の選択保護との対照付き）。
  func testOutsideHarnessTextSelectionDoesNotAbortAutoDockLandingOrFocusRestore() throws {
    let env = try makeLiveHarnessWindow(withWorkerRole: false)
    let (wc, _, _, _, _, _) = (env.wc, env.window, env.tab, env.body, env.stream, env.hub)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    try verifyTabRenameSelectionDoesNotAbortPendingAutoDockLanding(env: env)
    try verifyFocusRestoreIgnoresOutsideSelectionButProtectsInsideSelection(env: env)
  }

  /// 非テキスト系オーバーレイ（承認ポリシー・Usage・Attention）閉鎖時に `overlayDidChange()` が
  /// 背面ハーネスの旧 `firstResponder` で `pendingAutoDockLanding`・`pendingComposerFocus`・
  /// `preferredRegion` を破壊せず、`focusSelection()` で意図した着地先へ着地する。
  func testNonTextOverlayDismissPreservesPendingLandingComposerFocusAndAttentionPreferredRegion()
    throws
  {
    let env = try makeLiveHarnessWindow(withWorkerRole: true)
    let (wc, _, _, _, _, _) = (env.wc, env.window, env.tab, env.body, env.stream, env.hub)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    let dock = try verifyApprovalPolicyDismissPreservesPendingAutoDockLanding(env: env)
    let (draftDock, minimalComposer) = try verifyUsageDismissPreservesPendingComposerFocus(
      env: env, dock: dock)
    try verifySameTabAttentionJumpPreservesInquiryDockOverDraftComposer(
      env: env, dock: draftDock, minimalComposer: minimalComposer)
  }

  /// `windowDidResignKey` / `windowDidBecomeKey` により非 key 時は `activeFocus` を `.none` へ落とし、
  /// 非 key 背面での 0→1 許可到着後の前面復帰と、確認カード表示中（最小入力欄焦点中を含む）の
  /// 前面復帰の双方で 350ms ガードが再起動する。
  func testKeyWindowResignAndBecomeKeyArms350msConfirmGuardOnBackgroundArrivalAndReturn() throws {
    let env = try makeLiveHarnessWindow(withWorkerRole: false)
    let (wc, _, _, _, stream, _) = (env.wc, env.window, env.tab, env.body, env.stream, env.hub)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    var clock: TimeInterval = 8_000
    stream.inquiryDock.monotonicNow = { clock }

    try verifyNonKeyBackgroundArrivalReArmsGuardOnBecomeKey(
      env: env, advanceClock: { clock += $0 })
    try verifyBecomeKeyArmsClickThroughGuardEvenWhenComposerFocused(
      env: env, advanceClock: { clock += $0 })
  }

  // MARK: - Outside Selection Helpers

  private func verifyTabRenameSelectionDoesNotAbortPendingAutoDockLanding(
    env: LiveHarnessWindow
  ) throws {
    let (wc, window, _, body, stream, _) = (
      env.wc, env.window, env.tab, env.body, env.stream, env.hub
    )
    _ = try awaitMountedComposer(stream: stream, window: window)

    // 1. タブ改名（ハーネス面外で全選択中）に確認ドック未マウントのまま 0→1 同期到着 →
    //    改名欄を奪わず pendingAutoDockLanding == true で保留する。
    let renameEditor = try beginTabRenameWithSelection(wc: wc, window: window, body: body)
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

    // 2. 改名キャンセル（endTabRename → focusSelection）: dock 未マウントのままでも面外選択で
    //    pendingAutoDockLanding を誤破棄せず hostView へ着地し、遅延マウントで dock へ着地する。
    wc.statusModel.onCancelRename()
    XCTAssertTrue(
      stream.focusCoordinator.pendingAutoDockLanding,
      "ハーネス面外の改名選択終了時に pendingAutoDockLanding を誤破棄せず保留を維持する")
    XCTAssertTrue(
      window.firstResponder === body.hostView,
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
    body.hostView.addSubview(streamOther)
    defer { streamOther.removeFromSuperview() }

    // ハーネス面内の非空選択中に 0→1 到着 → 選択保護で preferredRegion = .composer・pending なし。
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

    // 確認カード単体（pendingAutoDockLanding == false）でハーネス面外の選択中改名欄から戻ると確認カードへ着地。
    _ = try beginTabRenameWithSelection(wc: wc, window: window, body: body)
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
    body: HarnessTabBody
  ) throws -> NSTextView {
    wc.beginTabRename()
    pumpMain(
      until: { window.firstResponder is NSTextView && !body.hostView.focusIsInside },
      timeout: Support.timeout, "タブ改名欄へ焦点が移る")
    let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
    if editor.selectedRange().length == 0 {
      editor.selectAll(nil)
    }
    XCTAssertFalse(body.hostView.focusIsInside, "前提: 改名欄はハーネス面外にある")
    XCTAssertTrue(
      HarnessFocusCoordinator.hasActiveTextSelection(editor), "前提: 改名欄に非空選択がある")
    return editor
  }

  // MARK: - Non-Text Overlay Dismiss Helpers

  private func verifyApprovalPolicyDismissPreservesPendingAutoDockLanding(
    env: LiveHarnessWindow
  ) throws -> HarnessInquiryFocusView {
    let (wc, window, harnessTab, _, stream, hub) = (
      env.wc, env.window, env.tab, env.body, env.stream, env.hub
    )
    let composer = try awaitMountedComposer(stream: stream, window: window)
    window.makeFirstResponder(composer)

    // 非テキスト系（承認ポリシー）を開いた直後は window.firstResponder === composer が残る。
    wc.showHarnessApprovalPolicyPalette(for: harnessTab)
    XCTAssertEqual(wc.model.overlay, .harnessApprovalPolicyPalette)
    XCTAssertTrue(window.firstResponder === composer, "前提: 非テキスト系オーバーレイ中は旧 composer が残る")

    // 確認ドック未マウントのまま 0→1 同期到着 → 承認ポリシー自動閉鎖 → reconfirmFocusNextTick 通過。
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

    // その後レイアウトで確認ドックがマウントされたタイミングで自動着地する。
    let syncDock = try awaitMountedDockFocus(stream: stream, window: window)
    pumpMain(
      until: { window.firstResponder === syncDock },
      timeout: Support.timeout,
      "非テキスト系オーバーレイ閉鎖で旧 composer による pendingAutoDockLanding 破壊が起きず確認カードへ着地する")

    // 後続の Usage / Attention 検証用に実ハブの許可待ちへ切り替える。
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

    // Usage ポップオーバー（非テキスト系）開中は旧 dock が firstResponder に残る。
    wc.showHarnessUsagePopover(for: harnessTab)
    XCTAssertEqual(wc.model.overlay, .harnessUsagePopover)
    XCTAssertTrue(window.firstResponder === dock, "前提: Usage ポップオーバー中は旧 dock が残る")

    // 開中に問い合わせが全解消すると pendingComposerFocus が立ち、閉鎖時に旧 dock で上書きされない。
    try hub.answer(inquiryId: activeId, with: .permission(optionId: "allow"))
    pumpMain(until: { stream.inquiries.isEmpty }, timeout: Support.timeout)
    wc.dismissPalette()
    let composer = try awaitComposerLanding(
      stream: stream, window: window,
      "Usage ポップオーバー閉鎖で旧 dock に pendingComposerFocus を上書きされず入力欄へ着地する")
    flush(window)
    nextTurn()
    XCTAssertTrue(window.firstResponder === composer, "次 tick 再確定後も入力欄に留まる")

    // 下書きあり状態で 0→1 許可到着させ、次検証用の「下書きあり最小入力欄」を用意する。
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
        wc.flushChrome()
        return wc.attentionStore.rows.contains {
          $0.tabId == harnessTab.id && $0.state == "waiting"
        }
      },
      timeout: Support.timeout, "同一ハーネスタブの waiting Attention 行が立つ")
    let row = try XCTUnwrap(
      wc.attentionStore.rows.first { $0.tabId == harnessTab.id && $0.state == "waiting" })

    // 下書きあり最小入力欄に焦点がある同一タブから ⌘⌘ Attention ジャンプ。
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

  // MARK: - Key Window Guard Helpers

  private func verifyNonKeyBackgroundArrivalReArmsGuardOnBecomeKey(
    env: LiveHarnessWindow,
    advanceClock: (TimeInterval) -> Void
  ) throws {
    let (wc, window, harnessTab, _, stream, hub) = (
      env.wc, env.window, env.tab, env.body, env.stream, env.hub
    )
    window.makeFirstResponder(try awaitMountedComposer(stream: stream, window: window))
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .composer)

    // 1. 他アプリへ切替（非 key）中に 0→1 許可到着し 1.0s 経過。
    window.isKey = false
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .none, "非 key 化で activeFocus を .none へ落とす")
    hub.submitHuman("!permission nonkey-arrival")
    let first = try Support.waitForPermission(in: hub, title: "nonkey-arrival", sessionId: "s1")
    let dock = try awaitMountedDockFocus(stream: stream, window: window)
    pumpMain(until: { window.firstResponder === dock }, timeout: Support.timeout)
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .none, "非 key 中は .dock 扱いにならない")
    advanceClock(1.0)

    // 2. オーバーレイ開中の key 復帰では activeFocus を .none に保つ。
    wc.showHarnessUsagePopover(for: harnessTab)
    window.isKey = true
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .none, "オーバーレイ開中の key 復帰は .none 維持")
    window.isKey = false
    wc.dismissPalette()
    advanceClock(1.0)

    // 3. オーバーレイなしの前面復帰（非 key → key）で .dock へ再進入し 350ms ガードが起動する。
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

    // 非 key 化 → 到着ガード期限切れ → key 復帰（activeFocus は .composer で .dock 進入は起きない）。
    advanceClock(1.0)
    window.isKey = false
    advanceClock(1.0)
    window.isKey = true
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .composer)

    // それでも windowDidBecomeKey の明示ガード再起動でクリック透過（許可・自動許可昇格）を抑止する。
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
