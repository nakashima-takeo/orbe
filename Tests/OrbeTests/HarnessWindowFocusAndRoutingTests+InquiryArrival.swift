import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 確認要求 0→1 到着時の自動フォーカス（空・非変換・非選択）と統一 350ms ガード
/// （到着・進入で起動し、`.dock` 滞在中の選択肢クリックでは再起動しない）、空選択残留の非阻害、
/// ツールバー由来 3 種ポップオーバーの確認到着時自動閉鎖と開封抑止（`⌘M` 実 `performKeyEquivalent` 含む）、
/// および Usage ポップオーバーの確認到着時維持・開閉許可・閉鎖後 350ms ガードを守る。
extension HarnessWindowFocusAndRoutingTests {
  /// 空の入力欄に焦点がある状態で許可要求が届くと、入力欄を畳んで確認カードへ自動着地し、
  /// 直後 350ms 以内の `Enter` / `Esc` は抑止、350ms 経過後の `Enter` で即承認・解消後に再マウント入力欄へ戻る。
  /// 空選択残留の非入力レスポンダーは自動着地を阻害せず、`.dock` 滞在中の選択肢クリック直後は 350ms 再起動しない。
  func testInquiryArrivalAutoFocusesDockWith350msGuardAndDockStayOptionClick() throws {
    let env = try makeLiveHarnessWindow(withWorkerRole: false)
    let (wc, _, _, _, stream, _) = (
      env.wc, env.window, env.tab, env.body, env.stream, env.hub
    )
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    var clock: TimeInterval = 5_000
    stream.inquiryDock.monotonicNow = { clock }

    try verifyFirstArrivalGuardConfirmAndComposerReturn(
      env: env, advanceClock: { clock += $0 })
    try verifyEmptyResidualAutoFocusAndDockStayOptionClick(
      env: env, advanceClock: { clock += $0 })
    try verifyDockGuardCtrlCAndHostOtherTabTransitions(
      env: env, advanceClock: { clock += $0 })
  }

  /// ツールバー由来 3 種ポップオーバー（承認ポリシー・モデル・セッション）は確認到着で自動閉鎖され確認待ち中は
  /// 開封抑止（実 `window.performKeyEquivalent` の `⌘M` 含む）される一方、Usage ポップオーバーは確認到着時も維持され
  /// 確認待ち中も開閉でき、パレット／Usage 閉鎖・別タブ復帰での `.none → .dock` 進入で 350ms ガードが再起動する。
  func testFocusRestoreAfterOverlayOrTabSwitchArms350msGuardAndToolbarPopoversAutoDismiss() throws {
    let env = try makeLiveHarnessWindow(withWorkerRole: false)
    let (wc, window, harnessTab, _, stream, hub) = (
      env.wc, env.window, env.tab, env.body, env.stream, env.hub
    )
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    var clock: TimeInterval = 6_000
    stream.inquiryDock.monotonicNow = { clock }

    // 1. 承認ポリシーポップオーバー開中の確認到着 → 自動閉鎖＋確認カード自動着地。
    window.makeFirstResponder(try awaitMountedComposer(stream: stream, window: window))
    wc.showHarnessApprovalPolicyPalette(for: harnessTab)
    XCTAssertEqual(wc.model.overlay, .harnessApprovalPolicyPalette)
    hub.submitHuman("!permission restore-after-popover")
    let inquiry = try Support.waitForPermission(
      in: hub, title: "restore-after-popover", sessionId: "s1")
    let dock = try awaitMountedDockFocus(stream: stream, window: window)
    pumpMain(
      until: { wc.model.overlay == .none && window.firstResponder === dock },
      timeout: Support.timeout, "確認到着で承認ポリシーポップオーバーが閉じて確認カードへ自動着地する")
    XCTAssertFalse(stream.showsComposerInput)

    // 2. パレット閉鎖・別タブ復帰・Usage ポップオーバー開閉での確認カード復帰と 350ms ガード、
    //    および確認待ち中の ⌘M（実 performKeyEquivalent）・ツールバー系 3 種開封抑止。
    verifyOverlayTabAndUsageFocusRestoreAndSuppression(
      env: env, inquiryId: inquiry.id, dock: dock, advanceClock: { clock += $0 })

    // 3. 350ms 経過後の Enter で承認 → 非確認待ちでの ⌘M 対照、モデル／セッション自動閉鎖、Usage 維持。
    clock += 0.50
    deliverKeyDown(NSEvent.key("\r", []), to: window)
    pumpMain(
      until: { !hub.inquiries.contains { $0.id == inquiry.id } },
      timeout: Support.timeout, "350ms 経過後の Enter で承認する")
    try verifyToolbarPopoversAutoDismissAndUsagePreservedOnArrival(env: env)
  }

  // MARK: - Helpers

  private func verifyFirstArrivalGuardConfirmAndComposerReturn(
    env: LiveHarnessWindow,
    advanceClock: (TimeInterval) -> Void
  ) throws {
    let (window, stream, hub) = (env.window, env.stream, env.hub)
    window.makeFirstResponder(try awaitMountedComposer(stream: stream, window: window))
    hub.submitHuman("!permission arrival-first")
    let first = try Support.waitForPermission(in: hub, title: "arrival-first", sessionId: "s1")
    let dock = try awaitMountedDockFocus(stream: stream, window: window)
    pumpMain(
      until: { window.firstResponder === dock },
      timeout: Support.timeout, "空・非変換・非選択の 0→1 到着で確認カードへ自動着地する")
    XCTAssertFalse(stream.showsComposerInput, "空の下書きで到着したら入力欄を畳む")
    XCTAssertEqual(stream.inquiryDock.permissionDraft(for: first.id).selectedButtonIndex, 0)

    advanceClock(0.10)
    deliverKeyDown(NSEvent.key("\r", []), to: window)
    deliverKeyDown(NSEvent.key("\u{1b}", []), to: window)
    XCTAssertTrue(
      hub.inquiries.contains { $0.id == first.id },
      "着地直後 350ms 以内の Enter / Esc は誤確定・誤拒否を抑止する")

    advanceClock(0.30)
    deliverKeyDown(NSEvent.key("\r", []), to: window)
    pumpMain(until: { stream.inquiries.isEmpty && !hub.hasRunningTurn }, timeout: Support.timeout)
    _ = try awaitComposerLanding(
      stream: stream, window: window, "解消後は再マウントした入力欄へ焦点を戻す")
  }

  private func verifyEmptyResidualAutoFocusAndDockStayOptionClick(
    env: LiveHarnessWindow,
    advanceClock: (TimeInterval) -> Void
  ) throws {
    let (window, body, stream, hub) = (env.window, env.body, env.stream, env.hub)
    let emptyOther = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 40))
    emptyOther.string = "cleared selection"
    emptyOther.setSelectedRange(NSRange(location: 0, length: 0))
    body.hostView.addSubview(emptyOther)
    defer { emptyOther.removeFromSuperview() }
    window.makeFirstResponder(emptyOther)

    let askLine = try Support.toolLine(
      "AskUserQuestion",
      [
        "questions": [
          [
            "question": "案を選択", "header": "選択", "multiSelect": false,
            "options": [
              ["label": "案1", "description": ""],
              ["label": "案2", "description": ""],
            ],
          ]
        ]
      ])
    hub.submitHuman(askLine)
    pumpMain(until: { stream.inquiries.count == 1 }, timeout: Support.timeout)
    let askId = try XCTUnwrap(stream.inquiryDock.activeInquiryId)
    let dock = try awaitMountedDockFocus(stream: stream, window: window)
    pumpMain(
      until: { window.firstResponder === dock },
      timeout: Support.timeout, "空選択の非入力レスポンダー残留は自動フォーカスを阻害しない")

    // 350ms 経過後、既に .dock に焦点がある状態で選択肢をクリックしても 350ms ガードが再起動せず直後の Enter が効く。
    advanceClock(0.50)
    stream.inquiryDock.selectSingleOption(at: 1, focusOtherIfSelected: false)
    XCTAssertTrue(window.firstResponder === dock)
    deliverKeyDown(NSEvent.key("\r", []), to: window)
    pumpMain(
      until: { hub.inquiries.isEmpty && !hub.hasRunningTurn },
      timeout: Support.timeout,
      ".dock 滞在中の選択肢クリック直後は 350ms ガードを再起動せず Enter で即確定できる")
    XCTAssertTrue(
      hub.entries(forSession: "s1").contains(.userAnswered(question: askId, answers: ["案2"])),
      "クリック選択した 2 番目の選択肢がそのまま送信される")
  }

  /// `.dock` 着地直後の 350ms ガード有効中でも `⌃C` は即座に会話を一括中断し、
  /// 非確認待ちの `.host`/`.other` → `Tab` で入力欄へ、確認待ち中の選択保護 `.other`/`.host` → `Tab` で確認カードへ移る。
  private func verifyDockGuardCtrlCAndHostOtherTabTransitions(
    env: LiveHarnessWindow,
    advanceClock: (TimeInterval) -> Void
  ) throws {
    let (window, body, stream, hub) = (env.window, env.body, env.stream, env.hub)
    let composer = try awaitComposerLanding(
      stream: stream, window: window, "次シナリオ前に入力欄へ復帰する")
    let otherView = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 40))
    body.hostView.addSubview(otherView)
    defer { otherView.removeFromSuperview() }

    // 1. 非確認待ちの .host / .other から Tab 1 打で入力欄へ移る。
    window.makeFirstResponder(body.hostView)
    deliverKeyDown(NSEvent.key("\t", []), to: window)
    XCTAssertTrue(window.firstResponder === composer, "非確認待ちの .host から Tab 1 打で入力欄へ移る")
    window.makeFirstResponder(otherView)
    deliverKeyDown(NSEvent.key("\t", []), to: window)
    XCTAssertTrue(window.firstResponder === composer, "非確認待ちの .other から Tab 1 打で入力欄へ移る")
    XCTAssertTrue(
      stream.handleLocalKeyDown(NSEvent.key("o", .control)), "入力欄に焦点がある間も ⌃O を処理し、入力欄へ渡さない")

    // 2. 選択保護中の .other（確認待ち）および .host から Tab 1 打で確認カード本体へ移る。
    otherView.string = "keep selection"
    otherView.setSelectedRange(NSRange(location: 0, length: 4))
    window.makeFirstResponder(otherView)
    hub.submitHuman("!permission guard-ctrlc-and-tab")
    let perm = try Support.waitForPermission(
      in: hub, title: "guard-ctrlc-and-tab", sessionId: "s1")
    let dock = try awaitMountedDockFocus(stream: stream, window: window)
    nextTurn()
    XCTAssertTrue(window.firstResponder === otherView, "前提: 選択保護で .other に留まる")

    deliverKeyDown(NSEvent.key("\t", []), to: window)
    XCTAssertTrue(window.firstResponder === dock, "選択保護中の .other から Tab 1 打で確認カード本体へ移る")
    window.makeFirstResponder(body.hostView)
    deliverKeyDown(NSEvent.key("\t", []), to: window)
    XCTAssertTrue(window.firstResponder === dock, "確認待ち中の .host から Tab 1 打で確認カード本体へ移る")

    // 3. .dock 着地直後の 350ms ガード有効中（Enter/Esc 抑止中）でも ⌃C は即座に会話を一括中断する。
    advanceClock(0.10)
    deliverKeyDown(NSEvent.key("\r", []), to: window)
    deliverKeyDown(NSEvent.key("\u{1b}", []), to: window)
    XCTAssertTrue(
      hub.inquiries.contains { $0.id == perm.id }, "前提: 350ms ガード中で Enter/Esc は抑止される")
    deliverKeyDown(NSEvent.key("c", .control), to: window)
    pumpMain(
      until: { hub.inquiries.isEmpty && !hub.hasRunningTurn },
      timeout: Support.timeout, ".dock 350ms ガード有効中でも ⌃C は即座に会話を一括中断する")
  }

  private func verifyOverlayTabAndUsageFocusRestoreAndSuppression(
    env: LiveHarnessWindow,
    inquiryId: String,
    dock: HarnessInquiryFocusView,
    advanceClock: (TimeInterval) -> Void
  ) {
    let (wc, window, harnessTab, hub) = (env.wc, env.window, env.tab, env.hub)

    // パレット閉鎖で .none → .dock 進入し 350ms ガードが再起動する。
    advanceClock(1.0)
    wc.showAttentionPalette()
    XCTAssertEqual(wc.model.overlay, .attentionPalette)
    wc.dismissPalette()
    flush(window)
    XCTAssertTrue(window.firstResponder === dock, "パレット閉鎖後の焦点復帰で確認カードへ戻る")
    deliverKeyDown(NSEvent.key("\r", []), to: window)
    XCTAssertTrue(
      hub.inquiries.contains { $0.id == inquiryId },
      "パレット閉鎖直後の Enter は .none → .dock 進入の 350ms ガードで抑止される")

    // 別タブ復帰でも .none → .dock 進入し 350ms ガードが再起動する。
    advanceClock(1.0)
    wc.select(.tab(wc.current.tabs[0]))
    wc.select(.tab(harnessTab))
    flush(window)
    XCTAssertTrue(window.firstResponder === dock, "タブ切替復帰で確認カードへ戻る")
    deliverKeyDown(NSEvent.key("\r", []), to: window)
    XCTAssertTrue(
      hub.inquiries.contains { $0.id == inquiryId },
      "別タブ復帰直後の Enter は .none → .dock 進入の 350ms ガードで抑止される")

    // 確認待ち中は実 performKeyEquivalent の ⌘M・ツールバー系 3 種を抑止する。
    XCTAssertTrue(
      window.performKeyEquivalent(with: NSEvent.key("m", .command)),
      "確認待ち中も実 performKeyEquivalent 経由の ⌘M を消費する")
    XCTAssertEqual(wc.model.overlay, .none, "確認待ち中は実 performKeyEquivalent 経由の ⌘M を抑止する")
    wc.showHarnessModelPalette(for: harnessTab)
    wc.showHarnessApprovalPolicyPalette(for: harnessTab)
    wc.showHarnessSessionsPalette(for: harnessTab)
    XCTAssertEqual(wc.model.overlay, .none, "確認待ち中はツールバー由来 3 種ポップオーバーを開かない")

    // フッター帯の Usage ポップオーバーは確認待ち中も開閉でき、閉鎖復帰で 350ms ガードが再起動する。
    advanceClock(1.0)
    wc.showHarnessUsagePopover(for: harnessTab)
    XCTAssertEqual(wc.model.overlay, .harnessUsagePopover, "確認待ち中も Usage ポップオーバーは開ける")
    wc.dismissPalette()
    flush(window)
    XCTAssertTrue(window.firstResponder === dock, "Usage ポップオーバー閉鎖で確認カードへ戻る")
    deliverKeyDown(NSEvent.key("\r", []), to: window)
    XCTAssertTrue(
      hub.inquiries.contains { $0.id == inquiryId },
      "Usage ポップオーバー閉鎖直後の Enter も .none → .dock 進入の 350ms ガードで抑止される")
  }

  private func verifyToolbarPopoversAutoDismissAndUsagePreservedOnArrival(
    env: LiveHarnessWindow
  ) throws {
    let (wc, window, harnessTab, stream, hub) = (
      env.wc, env.window, env.tab, env.stream, env.hub
    )
    _ = try awaitComposerLanding(
      stream: stream, window: window, "対照前に入力欄へ復帰し ownsKeyRouting を満たす")

    // 対照: 非確認待ちで同じ window.performKeyEquivalent(⌘M) を送るとモデルポップオーバーが開く。
    XCTAssertTrue(
      window.performKeyEquivalent(with: NSEvent.key("m", .command)),
      "対照: 非確認待ちでは実 performKeyEquivalent(⌘M) がモデルポップオーバーを開く")
    XCTAssertEqual(wc.model.overlay, .harnessModelPalette)

    // モデルポップオーバー開中の確認到着 → 自動閉鎖。
    hub.submitHuman("!permission dismiss-model")
    let modelPerm = try Support.waitForPermission(in: hub, title: "dismiss-model", sessionId: "s1")
    pumpMain(
      until: { wc.model.overlay == .none && wc.model.harnessModelPalette == nil },
      timeout: Support.timeout, "確認到着でモデルポップオーバーが自動で閉じる")
    try hub.answer(inquiryId: modelPerm.id, with: .permission(optionId: "allow"))
    pumpMain(until: { stream.inquiries.isEmpty }, timeout: Support.timeout)

    // セッションポップオーバー開中の確認到着 → 自動閉鎖。
    wc.showHarnessSessionsPalette(for: harnessTab)
    XCTAssertEqual(wc.model.overlay, .harnessSessionsPalette)
    hub.submitHuman("!permission dismiss-sessions")
    let sessionsPerm = try Support.waitForPermission(
      in: hub, title: "dismiss-sessions", sessionId: "s1")
    pumpMain(
      until: { wc.model.overlay == .none && wc.model.harnessSessionsPalette == nil },
      timeout: Support.timeout, "確認到着でセッションポップオーバーが自動で閉じる")
    try hub.answer(inquiryId: sessionsPerm.id, with: .permission(optionId: "allow"))
    pumpMain(until: { stream.inquiries.isEmpty }, timeout: Support.timeout)

    // Usage ポップオーバー開中の確認到着 → 閉じずに維持される。
    wc.showHarnessUsagePopover(for: harnessTab)
    XCTAssertEqual(wc.model.overlay, .harnessUsagePopover)
    hub.submitHuman("!permission keep-usage")
    let usagePerm = try Support.waitForPermission(in: hub, title: "keep-usage", sessionId: "s1")
    pumpMain(until: { stream.hasActiveInquiry }, timeout: Support.timeout)
    nextTurn()
    XCTAssertEqual(
      wc.model.overlay, .harnessUsagePopover,
      "確認到着でもフッター帯の Usage ポップオーバーは自動閉鎖せず維持する")
    wc.dismissPalette()
    try hub.answer(inquiryId: usagePerm.id, with: .permission(optionId: "allow"))
    pumpMain(until: { stream.inquiries.isEmpty }, timeout: Support.timeout)
  }
}
