import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 会話ストリームのキーボード移動（`⌘↑` / `⌘↓`・`PageUp` / `PageDown`・`Home` / `End`）を守る。
///
/// 壊れると何が起きるか。長い会話の末尾へ飛んでも下端の手前で止まる。慣性スクロール中の `⌘↓` が効かない。
/// 下端から離れたのに追記のたび末尾へ引き戻される。コードブロックの横スクロールを動かしてしまう。
extension HarnessStreamNavigationAndKeyTests {
  /// 行の高さが揃わない 60 ターンの会話で、先頭・末尾へ確実に着地し、ページ移動による下端からの離脱と下端への到達が
  /// 下端ピンとコンポーザー上段の表示へ反映される。
  func testKeyboardScrollReachesBothEndsOfLongStreamAndSyncsBottomPin() throws {
    let model = makeKeyboardScrollModel(turnCount: 60)
    let tracker = model.scrollTracker(for: "s1")
    let (window, scrollView) = try mountStreamScrollWindow(model: model, height: 400)
    defer { window.contentView = nil }

    model.jumpToBottom(animated: false)
    awaitKeyboardScroll(window, "⌘↓ で末尾へ着地してピンする") {
      self.isAtBottom(scrollView) && tracker.isPinnedToBottom && tracker.isNearBottom == true
    }
    XCTAssertFalse(model.showsComposerLiveStatus)

    model.jumpToTop()
    XCTAssertFalse(tracker.isPinnedToBottom, "⌘↑ で即座にピンを外す")
    awaitKeyboardScroll(window, "⌘↑ で先頭へ着地する") {
      scrollView.contentView.bounds.minY <= 1 && model.showsComposerLiveStatus
    }
    settleKeyboardScroll(window)
    XCTAssertLessThanOrEqual(scrollView.contentView.bounds.minY, 1, "行の実体化後も先頭に留まる")
    XCTAssertEqual(model.turnSpine.activeTurnIndex, 0)

    let topY = scrollView.contentView.bounds.minY
    model.scrollPage(.next)
    let pageStep = scrollView.contentView.bounds.minY - topY
    XCTAssertGreaterThan(pageStep, 300, "PageDown は可視高から重なりを引いたぶん進む")
    XCTAssertLessThan(pageStep, 400)
    settleKeyboardScroll(window)
    XCTAssertFalse(tracker.isPinnedToBottom)

    model.jumpToBottom(animated: false)
    awaitKeyboardScroll(window, "先頭付近から ⌘↓ で末尾へ着地する") {
      self.isAtBottom(scrollView) && tracker.isNearBottom == true && !model.showsComposerLiveStatus
    }
    settleKeyboardScroll(window)
    XCTAssertTrue(isAtBottom(scrollView))
    XCTAssertTrue(tracker.isPinnedToBottom)

    model.scrollPage(.previous)
    XCTAssertFalse(tracker.isPinnedToBottom, "PageUp の離脱は即座にピンを外す")
    XCTAssertTrue(model.showsComposerLiveStatus)
    settleKeyboardScroll(window)
    model.handleBodyChange(.hubEvent(.entriesAppended(sessionId: "s1", entries: [])))
    XCTAssertNil(model.sessionStates["s1"]?.scrollRequest, "離脱中は追記で引き戻さない")

    model.scrollPage(.next)
    XCTAssertFalse(tracker.isPinnedToBottom, "移動直後の実測だけではピンへ戻さない")
    awaitKeyboardScroll(window, "PageDown の下端到達が確定したらピンへ戻す") {
      tracker.isPinnedToBottom && !model.showsComposerLiveStatus
    }
  }

  /// 慣性減速中でも、利用者の `⌘↓` は末尾へ着地して下端ピンを保つ。自動追従は手動スクロールを妨げない。
  func testJumpToBottomLandsDuringMomentumScrolling() throws {
    let model = makeKeyboardScrollModel(turnCount: 20)
    let tracker = model.scrollTracker(for: "s1")
    let (window, scrollView) = try mountStreamScrollWindow(model: model, height: 400)
    defer { window.contentView = nil }
    model.jumpToBottom(animated: false)
    awaitKeyboardScroll(window, "前提: 末尾にいる") {
      self.isAtBottom(scrollView) && tracker.isNearBottom == true
    }

    sendTrackpadScroll(to: scrollView, dy: 0, phase: .began)
    sendTrackpadScroll(to: scrollView, dy: 200, phase: .changed)
    awaitKeyboardScroll(window, "前提: 手動スクロールで離脱する") { !tracker.isPinnedToBottom }
    sendTrackpadScroll(to: scrollView, dy: 0, phase: .ended)
    sendMomentumScroll(to: scrollView, dy: 40, phase: 1)
    sendMomentumScroll(to: scrollView, dy: 40, phase: 2)
    window.contentView?.layoutSubtreeIfNeeded()

    model.jumpToBottom(animated: false)
    window.contentView?.layoutSubtreeIfNeeded()
    sendMomentumScroll(to: scrollView, dy: 0, phase: 3)
    awaitKeyboardScroll(window, "慣性減速中の ⌘↓ で末尾へ着地する") {
      self.isAtBottom(scrollView) && tracker.isPinnedToBottom && !model.showsComposerLiveStatus
    }
    settleKeyboardScroll(window)
    XCTAssertTrue(isAtBottom(scrollView))
    XCTAssertTrue(tracker.isPinnedToBottom)
  }

  /// 1 画面に収まる会話の `⌘↑` は下端ピンだけを外し、`↓ 最新へ` は出さない。
  func testJumpToTopUnpinsShortStreamWithoutShowingLiveStatus() throws {
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: [liveScrollSummary(state: .working)],
      entriesBySession: ["s1": [.message(text: "短い回答")]],
      previewNow: Date(timeIntervalSince1970: 1_700_000_042))
    let tracker = model.scrollTracker(for: "s1")
    let (window, _) = try mountStreamScrollWindow(model: model, height: 400)
    defer { window.contentView = nil }
    awaitKeyboardScroll(window, "前提: 下端内と実測される") { tracker.isNearBottom == true }

    model.jumpToTop()
    awaitKeyboardScroll(window, "要求が消費される") {
      model.sessionStates["s1"]?.scrollRequest == nil
    }
    settleKeyboardScroll(window)
    XCTAssertFalse(tracker.isPinnedToBottom)
    XCTAssertFalse(model.showsComposerLiveStatus)

    model.jumpToBottom(animated: false)
    XCTAssertTrue(tracker.isPinnedToBottom)
  }

  /// タブを閉じた後と、ストリームを表示していない画面では何も動かさない。
  func testKeyboardScrollIsInertAfterCloseAndOutsideStream() throws {
    let model = makeKeyboardScrollModel(turnCount: 20)
    let (window, scrollView) = try mountStreamScrollWindow(model: model, height: 400)
    defer { window.contentView = nil }
    XCTAssertNotNil(model.scrollTracker(for: "s1").scrollLatch, "前提: 表示中は登録される")
    model.cancelBackgroundWork()
    XCTAssertNil(model.scrollTracker(for: "s1").scrollLatch)
    let y = scrollView.contentView.bounds.minY
    model.scrollPage(.next)
    XCTAssertEqual(scrollView.contentView.bounds.minY, y)

    let draft = HarnessStreamModel.preview(screenMode: .draft(banner: nil))
    XCTAssertFalse(draft.handleFaceAction(.scrollToTop), "ドラフトの ⌘↑ は入力欄へ素通しする")
    XCTAssertFalse(draft.handleFaceAction(.scrollToBottom))
    XCTAssertFalse(draft.handleLocalKeyDown(.specialKey(.pageUp)))
    XCTAssertNil(draft.sessionStates[draft.activeDisplayedSessionId]?.scrollRequest)
  }

  /// 反転・非反転の座標系で、余白を含む端の計算・ページ移動の端での打ち切り・下端判定が揃う。
  func testScrollMathRespectsInsetsAndFlippedness() {
    let document = NSRect(x: 0, y: 0, width: 100, height: 1_000)
    let insets = NSEdgeInsets(top: 10, left: 0, bottom: 20, right: 0)
    for isFlipped in [true, false] {
      let probe = NSRect(x: 0, y: 0, width: 100, height: 200)
      let (topY, bottomY) = HarnessStreamScrollMath.verticalBounds(
        documentBounds: document, clipBounds: probe, contentInsets: insets, isFlipped: isFlipped)
      XCTAssertEqual(topY, isFlipped ? -10 : 810)
      XCTAssertEqual(bottomY, isFlipped ? 820 : -20)

      func page(_ direction: HarnessTurnDirection, from y: CGFloat) -> CGFloat {
        HarnessStreamScrollMath.pageTargetY(
          direction: direction, documentBounds: document,
          clipBounds: NSRect(x: 0, y: y, width: 100, height: 200), contentInsets: insets,
          isFlipped: isFlipped)
      }
      XCTAssertEqual(page(.previous, from: topY), topY, "先頭で止まる")
      XCTAssertEqual(page(.next, from: bottomY), bottomY, "末尾で止まる")
      XCTAssertEqual(abs(page(.next, from: 400) - 400), 138, "可視高 170 から重なり 32 を引く")
      XCTAssertEqual(page(.next, from: 400) > 400, isFlipped)

      func atBottom(_ y: CGFloat) -> Bool {
        HarnessStreamScrollMath.isAtBottom(
          documentBounds: document, clipBounds: NSRect(x: 0, y: y, width: 100, height: 200),
          contentInsets: insets, isFlipped: isFlipped)
      }
      XCTAssertTrue(atBottom(bottomY))
      XCTAssertFalse(atBottom(topY))
    }
  }

  /// ページ／端移動キーの分類と、修飾付きの除外。
  func testScrollKeyClassification() {
    let scrollKeys: [(NSEvent.SpecialKey, HarnessStreamScrollKey)] = [
      (.pageUp, .pageUp), (.pageDown, .pageDown), (.home, .home), (.end, .end),
    ]
    for (special, expected) in scrollKeys {
      XCTAssertEqual(HarnessStreamKeyAction.scrollKey(for: .specialKey(special)), expected)
      XCTAssertEqual(
        HarnessStreamKeyAction.scrollKey(for: .specialKey(special, .function)), expected,
        "Fn 併用も受ける")
      for flags in [NSEvent.ModifierFlags.shift, .command, .option, .control] {
        XCTAssertNil(HarnessStreamKeyAction.scrollKey(for: .specialKey(special, flags)))
      }
    }
  }

  // MARK: - Helpers

  private func makeKeyboardScrollModel(turnCount: Int) -> HarnessStreamModel {
    let entries = (0..<turnCount).flatMap { turn -> [HarnessEntry] in
      [
        .delivered(items: [
          HarnessDeliveredItem(kind: .human, summary: "t\(turn)", shown: "依頼 \(turn)")
        ]),
        .message(
          text: Array(repeating: "回答 \(turn) の段落です。", count: 1 + turn % 7)
            .joined(separator: "\n\n")
            + "\n\n```swift\nlet wide = \"\(String(repeating: "x", count: 200))\"\n```"),
      ]
    }
    return HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: [liveScrollSummary(state: .working)],
      entriesBySession: ["s1": entries], previewNow: Date(timeIntervalSince1970: 1_700_000_042))
  }

  private func awaitKeyboardScroll(
    _ window: NSWindow, _ message: String, until condition: @escaping () -> Bool
  ) {
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return condition()
      }, timeout: Support.timeout, message)
  }

  private func settleKeyboardScroll(_ window: NSWindow) {
    for _ in 0..<4 { flush(window) }
  }

  private func sendMomentumScroll(to scrollView: NSScrollView, dy: Int32, phase: Int64) {
    guard
      let event = CGEvent(
        scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: dy, wheel2: 0,
        wheel3: 0)
    else { return XCTFail("慣性スクロールのイベントを作れない") }
    event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
    event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: phase)
    event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(dy))
    if let nsEvent = NSEvent(cgEvent: event) { scrollView.scrollWheel(with: nsEvent) }
  }
}
