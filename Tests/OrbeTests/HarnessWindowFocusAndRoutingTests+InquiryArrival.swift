import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 確認要求 0→1 到着時の自動フォーカス（空・非変換・非選択）と 350ms 誤確定防止ガード、
/// 選択保護（非空選択は奪わず、空選択残留は阻害しない）、ツールバー由来ポップオーバー自動閉鎖、
/// およびオーバーレイ閉鎖・タブ復帰時の確認カード着地＆ 350ms ガードを守る。
extension HarnessWindowFocusAndRoutingTests {
  /// 空の入力欄に焦点がある状態で許可要求が届くと、入力欄を畳んで確認カードへ自動着地し、
  /// 直後 350ms 以内の `Enter` / `Esc` は抑止、350ms 経過後の `Enter` で即承認・`Esc` で拒否解決できる。
  /// 解消後は再マウントした入力欄へ自動で焦点が戻る。
  func testInquiryArrivalAutoFocusesDockWith350msGuardAndImmediateKeyboardConfirmAndEscape() throws
  {
    let env = try makeLiveHarnessWindow(withWorkerRole: false)
    let (wc, window, _, stream, hub) = (env.wc, env.window, env.body, env.stream, env.hub)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    var clock: TimeInterval = 5_000
    stream.inquiryDock.monotonicNow = { clock }

    // 1. 空の入力欄に焦点がある状態で到着 → 確認カード単体へ畳み自動着地する。
    window.makeFirstResponder(try awaitMountedComposer(stream: stream, window: window))
    hub.submitHuman("!permission arrival-first")
    let first = try Support.waitForPermission(in: hub, title: "arrival-first", sessionId: "s1")
    let dock = try awaitMountedDockFocus(stream: stream, window: window)
    pumpMain(
      until: { window.firstResponder === dock },
      timeout: Support.timeout, "空・非変換・非選択の 0→1 到着で確認カードへ自動着地する")
    XCTAssertFalse(stream.showsComposerInput, "空の下書きで到着したら入力欄を畳む")
    XCTAssertEqual(stream.focusCoordinator.preferredRegion, .inquiryDock)
    XCTAssertEqual(stream.inquiryDock.permissionDraft(for: first.id).selectedButtonIndex, 0)

    // 到着・着地直後 350ms 以内の Enter / Esc は抑止される。
    clock += 0.10
    deliverKeyDown(NSEvent.key("\r", []), to: window)
    deliverKeyDown(NSEvent.key("\u{1b}", []), to: window)
    XCTAssertTrue(
      hub.inquiries.contains { $0.id == first.id },
      "着地直後 350ms 以内の Enter / Esc は誤確定・誤拒否を抑止する")

    // 350ms 経過後の Enter で初期選択 1 番目を即承認し、解消後は再マウントした入力欄へ戻る。
    clock += 0.30
    deliverKeyDown(NSEvent.key("\r", []), to: window)
    pumpMain(until: { stream.inquiries.isEmpty }, timeout: Support.timeout)
    _ = try awaitComposerLanding(
      stream: stream, window: window, "解消後は再マウントした入力欄へ焦点を戻す")

    // 2. 選択解除後の空 NSTextView が残留していても 0→1 自動フォーカスを阻害しない。
    let emptyOther = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 40))
    emptyOther.string = "cleared selection"
    emptyOther.setSelectedRange(NSRange(location: 0, length: 0))
    env.body.hostView.addSubview(emptyOther)
    defer { emptyOther.removeFromSuperview() }
    window.makeFirstResponder(emptyOther)

    hub.submitHuman("!permission arrival-second")
    let second = try Support.waitForPermission(in: hub, title: "arrival-second", sessionId: "s1")
    let dock2 = try awaitMountedDockFocus(stream: stream, window: window)
    pumpMain(
      until: { window.firstResponder === dock2 },
      timeout: Support.timeout, "空選択の非入力レスポンダー残留は自動フォーカスを阻害しない")

    // 350ms 経過後の Esc で許可を拒否（rejectOnce → rejectAlways → 中断の順）解決する。
    clock += 0.50
    deliverKeyDown(NSEvent.key("\u{1b}", []), to: window)
    pumpMain(
      until: { !hub.inquiries.contains { $0.id == second.id } },
      timeout: Support.timeout, "350ms 経過後の Esc で許可要求が解決される")
  }

  /// パレット閉鎖・別タブ復帰での焦点復帰は確認カード単体へ着地し、進入時点で 350ms ガードが再起動する。
  /// ツールバー由来ポップオーバー開中の確認到着は自動で閉じて確認カードへ自動着地する一方、Usage は維持される。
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

    // 1. ツールバー由来ポップオーバー（承認ポリシー）開中の確認到着 → 自動閉鎖＋確認カード着地。
    window.makeFirstResponder(try awaitMountedComposer(stream: stream, window: window))
    wc.showHarnessApprovalPolicyPalette(for: harnessTab)
    XCTAssertEqual(wc.model.overlay, .harnessApprovalPolicyPalette)
    hub.submitHuman("!permission restore-after-popover")
    let inquiry = try Support.waitForPermission(
      in: hub, title: "restore-after-popover", sessionId: "s1")
    let dock = try awaitMountedDockFocus(stream: stream, window: window)
    pumpMain(
      until: { wc.model.overlay == .none && window.firstResponder === dock },
      timeout: Support.timeout, "確認到着でツールバー由来ポップオーバーが閉じて確認カードへ自動着地する")
    XCTAssertFalse(stream.showsComposerInput)

    // 2. パレット開閉（閉鎖時の focusSelection）で確認カードへ戻り、350ms ガードが再起動する。
    clock += 1.0
    wc.showAttentionPalette()
    XCTAssertEqual(wc.model.overlay, .attentionPalette)
    wc.dismissPalette()
    flush(window)
    XCTAssertTrue(window.firstResponder === dock, "パレット閉鎖後の焦点復帰で確認カードへ戻る")
    deliverKeyDown(NSEvent.key("\r", []), to: window)
    XCTAssertTrue(
      hub.inquiries.contains { $0.id == inquiry.id },
      "パレット閉鎖直後の Enter は .none → .dock 進入の 350ms ガードで抑止される")

    // 3. 別タブから戻ったときの焦点復帰でも確認カードへ戻り、350ms ガードが再起動する。
    clock += 1.0
    wc.select(.tab(wc.current.tabs[0]))
    wc.select(.tab(harnessTab))
    flush(window)
    XCTAssertTrue(window.firstResponder === dock, "タブ切替復帰で確認カードへ戻る")
    deliverKeyDown(NSEvent.key("\r", []), to: window)
    XCTAssertTrue(
      hub.inquiries.contains { $0.id == inquiry.id },
      "別タブ復帰直後の Enter は .none → .dock 進入の 350ms ガードで抑止される")

    // 4. 確認待ち中は ⌘M・ツールバー系ポップオーバー開封が抑止される。
    deliverKeyDown(NSEvent.key("m", .command), to: window)
    wc.showHarnessModelPalette(for: harnessTab)
    wc.showHarnessApprovalPolicyPalette(for: harnessTab)
    wc.showHarnessSessionsPalette(for: harnessTab)
    XCTAssertEqual(wc.model.overlay, .none, "確認待ち中はツールバー系ポップオーバーを開かない")

    // 5. 350ms 経過後の Enter で承認できる。
    clock += 0.50
    deliverKeyDown(NSEvent.key("\r", []), to: window)
    pumpMain(
      until: { !hub.inquiries.contains { $0.id == inquiry.id } },
      timeout: Support.timeout, "350ms 経過後の Enter で承認する")
  }
}
