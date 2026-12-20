import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// 下端ピン追従スクロール・ワンショット `scrollRequest` クリア・`animated` 分離・
/// 送信時 `lastJumpedTurnIndex` 解除、および `localControlKey` / `dockKey` 全分類を守る。
extension HarnessStreamNavigationAndKeyTests {
  /// 下端ピン追従（既定ピン→即時追従、`jumpTurn` / `updateBottomPin(false)` で停止、
  /// `updateBottomPin(true)` / 送信で再開・`lastJumpedTurnIndex` クリア）と
  /// ワンショット `scrollRequest` 消費・セッション切替クリアを守る。
  func testBottomPinAutoScrollOneShotScrollRequestAndJumpCursorReset() throws {
    let sessions = [
      HarnessStreamSessionSummary(
        id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
        model: "claude-opus-4-6", state: .working, isConnected: true),
      HarnessStreamSessionSummary(
        id: "s2", seq: 2, kind: .codex, parentId: "s1", role: "worker", roleSource: .user,
        model: "gpt-5.4-codex", state: .idle, isConnected: true),
    ]
    let entries: [HarnessEntry] = [
      .delivered(items: [HarnessDeliveredItem(kind: .human, summary: "t0", shown: "質問0")]),
      .message(text: "回答0"),
      .delivered(items: [HarnessDeliveredItem(kind: .human, summary: "t1", shown: "質問1")]),
      .message(text: "回答1"),
    ]
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: sessions,
      entriesBySession: ["s1": entries, "s2": [.message(text: "子回答")]]
    )
    XCTAssertTrue(model.scrollTracker(for: "s1").isPinnedToBottom, "既定は下端ピン有効")
    model.updateNearBottom(true, in: "s1")

    // 1. ピン中の追記は animated: false のワンショット要求を末尾固定アンカーへ発行し、consumeScrollRequest で消える。
    model.handleBodyChange(.hubEvent(.entriesAppended(sessionId: "s1", entries: [])))
    let autoReq = try XCTUnwrap(model.sessionStates["s1"]?.scrollRequest)
    XCTAssertEqual(autoReq.targetId, HarnessSessionStreamView.bottomAnchorId)
    XCTAssertEqual(autoReq.anchor, .bottom)
    XCTAssertFalse(autoReq.animated, "自動追従は即時スクロール（animated: false）")
    model.consumeScrollRequest(serial: autoReq.serial &+ 99, in: "s1")
    XCTAssertNotNil(model.sessionStates["s1"]?.scrollRequest, "古い/不一致 serial ではクリアしない")
    model.consumeScrollRequest(serial: autoReq.serial, in: "s1")
    XCTAssertNil(model.sessionStates["s1"]?.scrollRequest, "一致 serial の消費でワンショットクリアされる")

    // 2. jumpTurn は animated: true でピンを解除し、以後の追記では自動追従しない。
    model.jumpTurn(.previous)
    let jumpReq = try XCTUnwrap(model.sessionStates["s1"]?.scrollRequest)
    XCTAssertTrue(jumpReq.animated, "ターンジャンプは animated: true")
    XCTAssertFalse(model.scrollTracker(for: "s1").isPinnedToBottom)
    XCTAssertNotNil(model.scrollTracker(for: "s1").lastJumpedTurnIndex)
    model.consumeScrollRequest(serial: jumpReq.serial, in: "s1")

    model.handleBodyChange(.hubEvent(.entriesAppended(sessionId: "s1", entries: [])))
    XCTAssertNil(model.sessionStates["s1"]?.scrollRequest, "ピン解除中は追記で自動追従しない")

    // 3. updateBottomPin(true) で追従再開し、自動追従時に lastJumpedTurnIndex もクリアされる。
    model.updateBottomPin(true, in: "s1")
    model.handleBodyChange(.hubEvent(.entriesAppended(sessionId: "s1", entries: [])))
    XCTAssertNotNil(model.sessionStates["s1"]?.scrollRequest)
    XCTAssertNil(model.scrollTracker(for: "s1").lastJumpedTurnIndex, "自動追従でジャンプカーソル解除")

    // 4. セッション切替・手動スクロール開始で未消費 scrollRequest をクリアする。
    model.inspectSession("s2")
    XCTAssertNil(model.sessionStates["s1"]?.scrollRequest, "セッション切替で元セッションの要求をクリア")
    model.inspectSession("s1")
    model.jumpTurn(.previous)
    XCTAssertNotNil(model.sessionStates["s1"]?.scrollRequest)
    model.markUserScrollStarted(in: "s1")
    XCTAssertNil(model.sessionStates["s1"]?.scrollRequest, "手動スクロール開始で要求をクリア")

    // 5. jumpToBottom() は animated: true で末尾固定アンカーへ移動し下端ピンへ復帰する。
    model.jumpTurn(.previous)
    XCTAssertFalse(model.scrollTracker(for: "s1").isPinnedToBottom)
    model.jumpToBottom()
    let bottomReq = try XCTUnwrap(model.sessionStates["s1"]?.scrollRequest)
    XCTAssertEqual(bottomReq.targetId, HarnessSessionStreamView.bottomAnchorId)
    XCTAssertEqual(bottomReq.anchor, .bottom)
    XCTAssertTrue(bottomReq.animated, "最新へボタンは animated: true")
    XCTAssertTrue(model.scrollTracker(for: "s1").isPinnedToBottom)
    XCTAssertNil(model.scrollTracker(for: "s1").lastJumpedTurnIndex)
  }

  /// 実 `HarnessHub` への `submitComposer()`（`scrollToBottom`）で下端ピン復帰と
  /// `lastJumpedTurnIndex` クリアが行われ、実 `HarnessSessionStreamView` マウントで要求が消費される。
  func testSubmitComposerScrollToBottomClearsLastJumpedTurnIndexAndViewConsumesRequest() throws {
    let hub = try Support.awaitMain { try await HarnessHub.start(Support.makeOptions()) }
    defer { Support.shutdown(hub) }
    let body = HarnessTabBody(
      conversationId: try XCTUnwrap(UUID(uuidString: hub.conversationId)),
      cwd: hub.cwd, hostView: HarnessTabHostView(), binding: .fresh())
    defer { body.detachForClose() }
    let model = HarnessStreamModel(body: body)
    body.onChange = { [weak model] change in
      MainActor.assumeIsolated { model?.handleBodyChange(change) }
    }
    body.attachHub(hub)
    hub.submitHuman("!say first")
    Support.waitForOutcomes(in: hub, atLeast: 1)

    model.jumpTurn(.previous)
    XCTAssertNotNil(model.scrollTracker(for: "s1").lastJumpedTurnIndex)
    XCTAssertFalse(model.scrollTracker(for: "s1").isPinnedToBottom)

    model.composer.updateDraftFromUser("!say second")
    model.submitComposer()
    XCTAssertTrue(model.scrollTracker(for: "s1").isPinnedToBottom, "送信で下端ピンへ復帰")
    XCTAssertNil(model.scrollTracker(for: "s1").lastJumpedTurnIndex, "送信の末尾移動でジャンプカーソル解除")
    let submitReq = try XCTUnwrap(model.sessionStates["s1"]?.scrollRequest)
    XCTAssertFalse(submitReq.animated)

    // 実 HarnessSessionStreamView の初期 onChange がワンショット要求を消費して nil に戻す。
    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 320),
      styleMask: [.borderless], backing: .buffered, defer: false)
    let hosting = NSHostingView(
      rootView: HarnessSessionStreamView(data: model.makeSessionStreamData(), liveStream: model)
        .frame(width: 640, height: 320)
        .environment(\.localization, LocalizationStore(language: .ja))
        .environment(\.chromeFontResolver, ChromeFontResolver())
    )
    window.contentView = hosting
    defer { window.contentView = nil }
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return model.sessionStates["s1"]?.scrollRequest == nil
      },
      timeout: Support.timeout, "ビューの onChange でワンショット scrollRequest が消費される")
  }

  /// 実 `NSHostingView` で「下端ピン成立 → 非ユーザー成長でピン維持 → 手動スクロールでピン解除 →
  /// 手動スクロールで下端復帰（`wasUser && newPhase == .idle`）」の一貫経路を守る。
  func testBottomPinNonUserGrowthPreservesPinThenManualScrollUnpins() throws {
    let sessions = [
      HarnessStreamSessionSummary(
        id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
        model: "claude-opus-4-6", state: .working, isConnected: true)
    ]
    let initialEntries = makeScrollBoundaryEntries(messageCount: 16)
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: sessions,
      entriesBySession: ["s1": initialEntries])
    let tracker = model.scrollTracker(for: "s1")

    let (window, scrollView) = try mountStreamScrollWindow(model: model)
    defer { window.contentView = nil }

    // 1. 下端ピンを成立させる（scrollManuallyToBottom で下端到達 → isAtBottom == true）。
    pinStreamToBottom(model: model, scrollView: scrollView, window: window)
    XCTAssertTrue(tracker.isPinnedToBottom)

    // 2. 非ユーザー成長で contentSize が伸長し非下端へ移っても下端ピンを維持する。
    growStreamEntriesNonUser(
      model: model, sessions: sessions, initialEntries: initialEntries,
      scrollView: scrollView, window: window)
    XCTAssertTrue(tracker.isPinnedToBottom, "非ユーザー成長だけでは下端ピンを解除しない")

    // 3. 非ユーザー成長直後の手動スクロール開始（.interacting 突入時点）で下端ピンが即座に解除される。
    tracker.lastJumpedTurnIndex = 0
    sendTrackpadScroll(to: scrollView, dy: 40, phase: .began)
    pumpMain(
      until: { tracker.lastJumpedTurnIndex == nil }, timeout: Support.timeout,
      "手動スクロール開始（.interacting）で onUserScrollStart が呼ばれる")
    XCTAssertFalse(
      tracker.isPinnedToBottom,
      "非ユーザー成長直後の手動スクロール開始時点で下端ピンが即座に解除される")
    sendTrackpadScroll(to: scrollView, dy: 40, phase: .changed)
    sendTrackpadScroll(to: scrollView, dy: 0, phase: .ended)
    flush(window)
    XCTAssertFalse(tracker.isPinnedToBottom)

    // 4. ピン解除後に下端方向へ手動スクロールして終了すると wasUser && newPhase == .idle で再ピンする。
    scrollManuallyToBottom(scrollView: scrollView, window: window)
    pumpMain(
      until: { tracker.isPinnedToBottom }, timeout: Support.timeout,
      "下端方向への手動スクロール終了（wasUser && newPhase == .idle）で下端ピンへ復帰する")
    XCTAssertTrue(isAtBottom(scrollView))
  }

  private func pinStreamToBottom(
    model: HarnessStreamModel,
    scrollView: NSScrollView,
    window: NSWindow
  ) {
    scrollManuallyToBottom(scrollView: scrollView, window: window)
    let tracker = model.scrollTracker(for: "s1")
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return tracker.isPinnedToBottom && self.isAtBottom(scrollView)
      },
      timeout: Support.timeout, "初期下端ピンが成立する")
  }

  private func growStreamEntriesNonUser(
    model: HarnessStreamModel,
    sessions: [HarnessStreamSessionSummary],
    initialEntries: [HarnessEntry],
    scrollView: NSScrollView,
    window: NSWindow
  ) {
    let heightBefore = scrollView.documentView?.bounds.height ?? 0
    let grownEntries =
      initialEntries
      + (0..<18).map { HarnessEntry.message(text: "追記メッセージ \($0): 非ユーザー成長を発生させる長文") }
    model.previewSource = HarnessStreamModel.PreviewSource(
      screenMode: .stream(banner: nil), cwd: "/Users/demo/orbe", sessions: sessions,
      entriesBySession: ["s1": grownEntries], pendingBySession: [:],
      activeGroupsByParent: [:], inquiries: [], waitsBySession: [:])
    model.rebuildCommittedForDisplayedSession()
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return (scrollView.documentView?.bounds.height ?? 0) > heightBefore + 100
          && !self.isAtBottom(scrollView)
      },
      timeout: Support.timeout, "非ユーザー成長により非下端へ移る")
    flush(window)
  }

  func scrollManuallyToBottom(scrollView: NSScrollView, window: NSWindow) {
    sendTrackpadScroll(to: scrollView, dy: 0, phase: .began)
    for _ in 0..<24 {
      guard let doc = scrollView.documentView else { break }
      let beforeY = scrollView.documentVisibleRect.origin.y
      let remaining = doc.bounds.height - scrollView.documentVisibleRect.maxY
      if remaining <= Theme.Layout.harnessScrollBottomPinThreshold { break }
      let step = Int32(min(200, max(1, ceil(remaining))))
      sendTrackpadScroll(to: scrollView, dy: -step, phase: .changed)
      pumpMain(
        until: {
          window.contentView?.layoutSubtreeIfNeeded()
          return scrollView.documentVisibleRect.origin.y > beforeY
        },
        timeout: Support.timeout, "下方向スクロールが次フレームで反映される")
    }
    sendTrackpadScroll(to: scrollView, dy: 0, phase: .ended)
    flush(window)
  }

  /// 手動スクロール中（`.interacting`・下端付近）に `jumpTurn(.previous)` のアニメーションスクロールが
  /// 割り込む `interacting -> animating` 遷移で、`isPinnedToBottom` が `true` へ誤復帰しないことを守る。
  func testInteractingToAnimatingTurnJumpDoesNotRestoreBottomPin() throws {
    let sessions = [
      HarnessStreamSessionSummary(
        id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
        model: "claude-opus-4-6", state: .working, isConnected: true)
    ]
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: sessions,
      entriesBySession: ["s1": makeScrollBoundaryEntries(messageCount: 12)])
    let tracker = model.scrollTracker(for: "s1")

    let (window, scrollView) = try mountStreamScrollWindow(model: model)
    defer { window.contentView = nil }

    model.updateBottomPin(true, in: "s1")
    model.requestScroll(
      to: HarnessSessionStreamView.bottomAnchorId, anchor: .bottom, animated: false, in: "s1")
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return model.sessionStates["s1"]?.scrollRequest == nil && self.isAtBottom(scrollView)
      },
      timeout: Support.timeout, "下端へピンする")
    XCTAssertTrue(tracker.isPinnedToBottom, "前提: 下端ピン有効状態から検証する")

    // 下端にいるまま手動スクロール開始（.interacting 突入を onUserScrollStart のクリアで確認）。
    tracker.lastJumpedTurnIndex = 0
    sendTrackpadScroll(to: scrollView, dy: 1, phase: .began)
    pumpMain(
      until: { tracker.lastJumpedTurnIndex == nil }, timeout: Support.timeout,
      ".interacting 突入で onUserScrollStart が呼ばれる")
    XCTAssertTrue(isAtBottom(scrollView), "前提: ターンジャンプ発行時点ではまだ下端にいる")

    model.jumpTurn(.previous)
    XCTAssertFalse(tracker.isPinnedToBottom)
    XCTAssertNotNil(model.sessionStates["s1"]?.scrollRequest, "jumpTurn が scrollRequest を発行する")
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return model.sessionStates["s1"]?.scrollRequest == nil
      },
      timeout: Support.timeout, "interacting 中の animated ターンジャンプ要求が消費される")
    flush(window)
    nextTurn()
    XCTAssertFalse(
      tracker.isPinnedToBottom,
      "interacting -> animating 遷移で下端ピンが true へ誤復帰しない")
    sendTrackpadScroll(to: scrollView, dy: 0, phase: .ended)
    flush(window)
  }

  func mountStreamScrollWindow(
    model: HarnessStreamModel
  ) throws -> (OffscreenOrbeWindowFake, NSScrollView) {
    let window = OffscreenOrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 420, height: 140),
      styleMask: [.borderless], backing: .buffered, defer: false)
    let hosting = NSHostingView(
      rootView: ObservedSessionStreamHost(model: model)
        .frame(width: 420, height: 140)
        .environment(\.localization, LocalizationStore(language: .ja))
        .environment(\.chromeFontResolver, ChromeFontResolver()))
    window.contentView = hosting
    placeOffscreen(window)
    flush(window)
    return (window, try XCTUnwrap(findScrollView(in: hosting)))
  }

  func makeScrollBoundaryEntries(messageCount: Int) -> [HarnessEntry] {
    [.delivered(items: [HarnessDeliveredItem(kind: .human, summary: "t0", shown: "ターン0")])]
      + (0..<messageCount).map {
        HarnessEntry.message(text: "メッセージ \($0): 高さを稼ぐための本文テキスト")
      }
  }

  private func findScrollView(in view: NSView) -> NSScrollView? {
    if let sv = view as? NSScrollView { return sv }
    for sub in view.subviews {
      if let found = findScrollView(in: sub) { return found }
    }
    return nil
  }

  func isAtBottom(_ scrollView: NSScrollView) -> Bool {
    guard let doc = scrollView.documentView else { return false }
    return (doc.bounds.height - scrollView.documentVisibleRect.maxY)
      <= Theme.Layout.harnessScrollBottomPinThreshold
  }

  func sendTrackpadScroll(to scrollView: NSScrollView, dy: Int32, phase: NSEvent.Phase) {
    guard
      let cgEvent = CGEvent(
        scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: dy, wheel2: 0,
        wheel3: 0)
    else { return }
    let cgPhase: Int64 =
      switch phase {
      case .began: 1
      case .changed: 2
      case .ended: 4
      case .cancelled: 8
      case .mayBegin: 128
      default: 0
      }
    cgEvent.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
    cgEvent.setIntegerValueField(.scrollWheelEventScrollPhase, value: cgPhase)
    cgEvent.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(dy))
    if let nsEvent = NSEvent(cgEvent: cgEvent) {
      scrollView.scrollWheel(with: nsEvent)
    }
  }

  /// `localControlKey(for:)` の全分類＋余分修飾拒否、および `dockKey(for:)` の全分類＋修飾・範囲外拒否を守る。
  func testLocalControlKeyAndDockKeyClassificationAndModifierRejection() {
    XCTAssertEqual(HarnessStreamKeyAction.localControlKey(for: .key("\u{1b}", [])), .escape)
    XCTAssertEqual(HarnessStreamKeyAction.localControlKey(for: .key("\t", [])), .tab)
    XCTAssertEqual(HarnessStreamKeyAction.localControlKey(for: .key("\u{19}", .shift)), .backtab)
    XCTAssertEqual(HarnessStreamKeyAction.localControlKey(for: .key("\t", .shift)), .backtab)
    XCTAssertEqual(HarnessStreamKeyAction.localControlKey(for: .key("c", .control)), .controlC)
    XCTAssertEqual(HarnessStreamKeyAction.localControlKey(for: .key("\u{03}", .control)), .controlC)

    for rejected in [
      NSEvent.key("\u{1b}", .command), NSEvent.key("\u{1b}", .option),
      NSEvent.key("\u{1b}", .control), NSEvent.key("\u{1b}", .shift),
      NSEvent.key("\t", .command), NSEvent.key("\t", .option), NSEvent.key("\t", .control),
      NSEvent.key("\u{19}", [.shift, .option]),
      NSEvent.key("c", [.control, .shift]), NSEvent.key("c", .command), NSEvent.key("c", .option),
    ] {
      XCTAssertNil(
        HarnessStreamKeyAction.localControlKey(for: rejected), "余分修飾付き制御キーは拒否する")
    }

    let up = String(UnicodeScalar(NSEvent.SpecialKey.upArrow.rawValue)!)
    let down = String(UnicodeScalar(NSEvent.SpecialKey.downArrow.rawValue)!)
    let left = String(UnicodeScalar(NSEvent.SpecialKey.leftArrow.rawValue)!)
    let right = String(UnicodeScalar(NSEvent.SpecialKey.rightArrow.rawValue)!)
    XCTAssertEqual(HarnessStreamKeyAction.dockKey(for: .key(up, [])), .up)
    XCTAssertEqual(HarnessStreamKeyAction.dockKey(for: .key(down, [])), .down)
    XCTAssertEqual(HarnessStreamKeyAction.dockKey(for: .key(left, [])), .left)
    XCTAssertEqual(HarnessStreamKeyAction.dockKey(for: .key(right, [])), .right)
    XCTAssertEqual(HarnessStreamKeyAction.dockKey(for: .key(" ", [])), .space)
    XCTAssertEqual(HarnessStreamKeyAction.dockKey(for: .key("\r", [])), .confirm)
    XCTAssertEqual(HarnessStreamKeyAction.dockKey(for: .key("\n", [])), .confirm)
    for digit in 1...9 {
      XCTAssertEqual(
        HarnessStreamKeyAction.dockKey(for: .key("\(digit)", [])), .digit(digit - 1))
    }

    for rejected in [
      NSEvent.key("0", []), NSEvent.key("a", []), NSEvent.key(up, .shift),
      NSEvent.key(down, .option), NSEvent.key("1", .command), NSEvent.key(" ", .control),
    ] {
      XCTAssertNil(HarnessStreamKeyAction.dockKey(for: rejected), "対象外・修飾付きキーは dockKey nil")
    }
  }
}
