import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 会話ストリームのキーボード移動（`⌘↑` / `⌘↓`・`PageUp` / `PageDown`・`Home` / `End`）を守る。
///
/// 壊れると何が起きるか。長い会話の末尾へ飛んでも下端の手前で止まる。手動スクロール中の `⌘↓` が効かない。
/// 下端から離れたのに追記のたび末尾へ引き戻される。コードブロックの横スクロールを動かしてしまう。
extension HarnessStreamNavigationAndKeyTests {
  /// 行の高さが揃わない 300 ターンの会話で、先頭・末尾へ確実に着地し、ページ移動による下端からの離脱と下端への到達が
  /// 下端ピンとコンポーザー上段の表示へ反映される。
  func testKeyboardScrollReachesBothEndsOfLongStreamAndSyncsBottomPin() throws {
    let model = makeKeyboardScrollModel(turnCount: 300)
    let tracker = model.scrollTracker(for: "s1")
    let (window, scrollView) = try mountStreamScrollWindow(model: model, height: 400)
    defer { window.contentView = nil }

    XCTAssertTrue(model.handleFaceAction(.scrollToBottom))
    awaitKeyboardScroll(window, "⌘↓ で末尾へ着地してピンする") {
      self.isAtBottom(scrollView) && tracker.isPinnedToBottom && tracker.isNearBottom == true
    }
    settleKeyboardScroll(window)
    XCTAssertFalse(model.showsComposerLiveStatus)

    XCTAssertTrue(model.handleFaceAction(.scrollToTop))
    XCTAssertFalse(tracker.isPinnedToBottom, "⌘↑ で即座にピンを外す")
    awaitKeyboardScroll(window, "⌘↑ で先頭へ着地する") {
      scrollView.contentView.bounds.minY <= 1 && model.showsComposerLiveStatus
    }
    settleKeyboardScroll(window)
    XCTAssertLessThanOrEqual(scrollView.contentView.bounds.minY, 1, "行の実体化後も先頭に留まる")
    XCTAssertEqual(model.turnSpine.activeTurnIndex, 0)

    let topY = scrollView.contentView.bounds.minY
    XCTAssertTrue(model.handleLocalKeyDown(.specialKey(.pageDown)))
    let pageStep = scrollView.contentView.bounds.minY - topY
    XCTAssertGreaterThan(pageStep, 300, "PageDown は可視高から重なりを引いたぶん進む")
    XCTAssertLessThan(pageStep, 400)
    settleKeyboardScroll(window)
    XCTAssertFalse(tracker.isPinnedToBottom)

    XCTAssertTrue(model.handleLocalKeyDown(.specialKey(.end)))
    awaitKeyboardScroll(window, "先頭付近から End で末尾へ着地する") {
      self.isAtBottom(scrollView) && tracker.isNearBottom == true && !model.showsComposerLiveStatus
    }
    settleKeyboardScroll(window)
    XCTAssertTrue(isAtBottom(scrollView))
    XCTAssertTrue(tracker.isPinnedToBottom)

    XCTAssertTrue(model.handleLocalKeyDown(.specialKey(.pageUp)))
    XCTAssertFalse(tracker.isPinnedToBottom, "PageUp の離脱は即座にピンを外す")
    XCTAssertTrue(model.showsComposerLiveStatus)
    settleKeyboardScroll(window)
    model.handleBodyChange(.hubEvent(.entriesAppended(sessionId: "s1", entries: [])))
    XCTAssertNil(model.sessionStates["s1"]?.scrollRequest, "離脱中は追記で引き戻さない")

    XCTAssertTrue(model.handleLocalKeyDown(.specialKey(.pageDown)))
    XCTAssertFalse(tracker.isPinnedToBottom, "移動直後の実測だけではピンへ戻さない")
    awaitKeyboardScroll(window, "PageDown の下端到達が確定したらピンへ戻す") {
      tracker.isPinnedToBottom && !model.showsComposerLiveStatus
    }
  }

  /// `PageDown` の後、遅延生成の行が推定高のままで下端に見えただけのときは、下端ピンへ戻さず追記でも引き戻さない。
  func testPageDownDoesNotPinWhenRowsGrowPastProvisionalBottom() {
    let model = makeKeyboardScrollModel(turnCount: 1)
    let tracker = model.scrollTracker(for: "s1")
    let document = FlippedDocumentView(frame: NSRect(x: 0, y: 0, width: 100, height: 500))
    let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 100, height: 400))
    scrollView.documentView = document
    let latch = BottomReachLatch()
    latch.attachScrollView(scrollView)
    model.registerScrollLatch(latch, for: "s1")
    tracker.isPinnedToBottom = false

    XCTAssertTrue(model.handleLocalKeyDown(.specialKey(.pageDown)))
    XCTAssertTrue(isAtBottom(scrollView), "前提: 移動直後は下端に見える")
    document.setFrameSize(NSSize(width: 100, height: 2_000))
    nextTurn()

    XCTAssertFalse(tracker.isPinnedToBottom)
    model.handleBodyChange(.hubEvent(.entriesAppended(sessionId: "s1", entries: [])))
    XCTAssertNil(model.sessionStates["s1"]?.scrollRequest)
  }

  /// 手動スクロールの途中でも、利用者の `⌘↓` は末尾へ着地して下端ピンを保つ。
  func testJumpToBottomLandsDuringManualScrolling() throws {
    let model = makeKeyboardScrollModel(turnCount: 20)
    let tracker = model.scrollTracker(for: "s1")
    let (window, scrollView) = try mountStreamScrollWindow(model: model, height: 400)
    defer { window.contentView = nil }
    XCTAssertTrue(model.handleFaceAction(.scrollToBottom))
    awaitKeyboardScroll(window, "前提: 末尾にいる") {
      self.isAtBottom(scrollView) && tracker.isNearBottom == true
    }
    sendTrackpadScroll(to: scrollView, dy: 0, phase: .began)
    sendTrackpadScroll(to: scrollView, dy: 200, phase: .changed)
    awaitKeyboardScroll(window, "前提: 手動スクロールで離脱する") { !tracker.isPinnedToBottom }

    XCTAssertTrue(model.handleFaceAction(.scrollToBottom))
    awaitKeyboardScroll(window, "手動スクロール中の ⌘↓ で末尾へ着地する") { self.isAtBottom(scrollView) }
    sendTrackpadScroll(to: scrollView, dy: 0, phase: .ended)
    settleKeyboardScroll(window)
    XCTAssertTrue(isAtBottom(scrollView))
    XCTAssertTrue(tracker.isPinnedToBottom)
    XCTAssertFalse(model.showsComposerLiveStatus)
  }

  /// 可視高を大きく超える長い回答が末尾に続く会話でも、先頭からの 1 回の `⌘↓` で最新回答の末尾へ着地する。
  func testJumpToBottomLandsWhenLastAnswersExceedViewport() throws {
    let model = makeKeyboardScrollModel(turnCount: 60, longTailCount: 4)
    let tracker = model.scrollTracker(for: "s1")
    let (window, scrollView) = try mountStreamScrollWindow(model: model, height: 400)
    defer { window.contentView = nil }
    XCTAssertTrue(model.handleFaceAction(.scrollToTop))
    settleKeyboardScroll(window)
    XCTAssertLessThanOrEqual(scrollView.contentView.bounds.minY, 1, "前提: 先頭にいる")

    XCTAssertTrue(model.handleFaceAction(.scrollToBottom))
    awaitBottomConvergence(window, model)
    XCTAssertTrue(isAtBottom(scrollView))
    XCTAssertTrue(tracker.isPinnedToBottom)
    XCTAssertEqual(tracker.isNearBottom, true)
  }

  /// 長大会話の先頭付近で手動スクロールしている途中でも、`⌘↓` は末尾へ着地して下端ピンを保つ。
  func testJumpToBottomLandsDuringManualScrollingNearTopOfLongStream() throws {
    let model = makeKeyboardScrollModel(turnCount: 300)
    let tracker = model.scrollTracker(for: "s1")
    let (window, scrollView) = try mountStreamScrollWindow(model: model, height: 400)
    defer { window.contentView = nil }
    XCTAssertTrue(model.handleFaceAction(.scrollToTop))
    settleKeyboardScroll(window)
    sendTrackpadScroll(to: scrollView, dy: 0, phase: .began)
    sendTrackpadScroll(to: scrollView, dy: -200, phase: .changed)
    awaitKeyboardScroll(window, "前提: 手動スクロール中になる") {
      tracker.scrollLatch?.isUserScrolling == true
    }

    XCTAssertTrue(model.handleFaceAction(.scrollToBottom))
    awaitBottomConvergence(window, model)
    XCTAssertTrue(isAtBottom(scrollView))
    XCTAssertTrue(tracker.isPinnedToBottom)
    sendTrackpadScroll(to: scrollView, dy: 0, phase: .ended)
    settleKeyboardScroll(window)
    XCTAssertTrue(isAtBottom(scrollView))
    XCTAssertTrue(tracker.isPinnedToBottom)
    XCTAssertEqual(tracker.isNearBottom, true)
  }

  /// 末尾への収束は、手動スクロール中でも下端が安定するまで続き、新しい操作で止まり、届かなければ有限回で終わる。
  func testBottomConvergenceContinuesWhileScrollingAndStopsOnNewIntentOrLimit() {
    let document = FlippedDocumentView(frame: NSRect(x: 0, y: 0, width: 100, height: 1_000))
    let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 100, height: 400))
    scrollView.documentView = document
    let latch = BottomReachLatch()
    latch.attachScrollView(scrollView)
    latch.isUserScrolling = true
    var moves = 0
    var settled: [Bool] = []
    func converge(growingTimes: Int) {
      moves = 0
      settled = []
      latch.convergeToBottom(
        move: {
          moves += 1
          scrollView.contentView.scroll(
            to: NSPoint(x: 0, y: document.frame.height - scrollView.contentView.bounds.height))
          if moves <= growingTimes {
            document.setFrameSize(NSSize(width: 100, height: document.frame.height + 1_000))
          }
        }, onSettled: { settled.append($0) })
    }

    converge(growingTimes: 5)
    pumpMain(until: { !latch.isConvergingToBottom }, timeout: Support.timeout)
    XCTAssertEqual(moves, 6, "伸びるたびに移動し直す")
    XCTAssertEqual(settled, [true])

    document.setFrameSize(NSSize(width: 100, height: document.frame.height + 1_000))
    converge(growingTimes: 5)
    nextTurn()
    latch.beginIntent(.userScrollStart)
    let movesAtCancel = moves
    for _ in 0..<4 { nextTurn() }
    XCTAssertGreaterThan(movesAtCancel, 0, "前提: 収束の途中で取り消す")
    XCTAssertEqual(moves, movesAtCancel, "新しい操作の後は移動しない")
    XCTAssertEqual(settled, [])

    converge(growingTimes: .max)
    pumpMain(until: { !latch.isConvergingToBottom }, timeout: Support.timeout)
    XCTAssertEqual(settled, [false], "届かないまま有限回で終わる")
  }

  /// `⌘↓` の直後に同じターンで `⌘↑` を押しても、先行の末尾移動で引き戻されず先頭に留まる。
  func testJumpToTopSupersedesJumpToBottomInSameTurn() throws {
    let model = makeKeyboardScrollModel(turnCount: 200)
    let tracker = model.scrollTracker(for: "s1")
    let (window, scrollView) = try mountStreamScrollWindow(model: model, height: 400)
    defer { window.contentView = nil }
    XCTAssertTrue(model.handleFaceAction(.scrollToTop))
    settleKeyboardScroll(window)

    for flushesBetween in [false, true] {
      XCTAssertTrue(model.handleFaceAction(.scrollToBottom))
      if flushesBetween {
        CATransaction.flush()
        XCTAssertNil(model.sessionStates["s1"]?.scrollRequest, "前提: 末尾移動が始まっている")
      }
      XCTAssertTrue(model.handleFaceAction(.scrollToTop))
      settleKeyboardScroll(window, turns: 20)
      XCTAssertLessThanOrEqual(scrollView.contentView.bounds.minY, 1, "\(flushesBetween)")
      XCTAssertFalse(tracker.isPinnedToBottom)
      XCTAssertEqual(tracker.isNearBottom, false)
    }
  }

  /// `⌘↓` の移動が始まった直後のターンジャンプも、末尾へ引き戻されず対象の発話へ着地する。
  func testTurnJumpSupersedesJumpToBottomInSameTurn() throws {
    let model = makeKeyboardScrollModel(turnCount: 200)
    let tracker = model.scrollTracker(for: "s1")
    let (window, scrollView) = try mountStreamScrollWindow(model: model, height: 400)
    defer { window.contentView = nil }
    XCTAssertTrue(model.handleFaceAction(.scrollToTop))
    settleKeyboardScroll(window)

    XCTAssertTrue(model.handleFaceAction(.scrollToBottom))
    CATransaction.flush()
    XCTAssertNil(model.sessionStates["s1"]?.scrollRequest, "前提: 末尾移動が始まっている")
    model.jumpToTurn(index: 0)
    awaitKeyboardScroll(window, "先頭ターンへ着地する") {
      tracker.visibleItemIDs.contains(model.displayedTurnAnchorIDs[0])
        && tracker.isNearBottom == false
    }
    settleKeyboardScroll(window, turns: 20)
    XCTAssertFalse(isAtBottom(scrollView))
    XCTAssertTrue(tracker.visibleItemIDs.contains(model.displayedTurnAnchorIDs[0]))
    XCTAssertFalse(tracker.isPinnedToBottom)
  }

  /// 1 画面に収まる会話の `Home` は下端ピンだけを外し、`↓ 最新へ` は出さない。続く `PageUp` でもピンは戻らない。
  func testJumpToTopUnpinsShortStreamWithoutShowingLiveStatus() throws {
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: [liveScrollSummary(state: .working)],
      entriesBySession: ["s1": [.message(text: "短い回答")]],
      previewNow: Date(timeIntervalSince1970: 1_700_000_042))
    let tracker = model.scrollTracker(for: "s1")
    let (window, _) = try mountStreamScrollWindow(model: model, height: 400)
    defer { window.contentView = nil }
    awaitKeyboardScroll(window, "前提: 下端内と実測される") { tracker.isNearBottom == true }

    XCTAssertTrue(model.handleLocalKeyDown(.specialKey(.home)))
    awaitKeyboardScroll(window, "要求が消費される") {
      model.sessionStates["s1"]?.scrollRequest == nil
    }
    settleKeyboardScroll(window)
    XCTAssertFalse(tracker.isPinnedToBottom)
    XCTAssertFalse(model.showsComposerLiveStatus)

    XCTAssertTrue(model.handleLocalKeyDown(.specialKey(.pageUp)))
    settleKeyboardScroll(window)
    XCTAssertFalse(tracker.isPinnedToBottom, "PageUp は下端内に留まってもピンへ戻さない")

    XCTAssertTrue(model.handleLocalKeyDown(.specialKey(.pageDown)))
    awaitKeyboardScroll(window, "PageDown の下端到達でピンへ戻す") { tracker.isPinnedToBottom }

    XCTAssertTrue(model.handleLocalKeyDown(.specialKey(.home)))
    XCTAssertFalse(tracker.isPinnedToBottom)
    XCTAssertTrue(model.handleLocalKeyDown(.specialKey(.end)))
    XCTAssertTrue(tracker.isPinnedToBottom)
  }

  /// ストリームを表示していない画面では、移動キーに介入せず入力欄へ渡す。
  func testScrollKeysPassThroughOutsideStream() {
    let draft = HarnessStreamModel.preview(screenMode: .draft(banner: nil))
    XCTAssertFalse(draft.handleFaceAction(.scrollToTop))
    XCTAssertFalse(draft.handleFaceAction(.scrollToBottom))
    XCTAssertFalse(draft.handleLocalKeyDown(.specialKey(.pageUp)))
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

  /// `longTailCount` は、末尾に続ける可視高より長い回答の件数。
  func makeKeyboardScrollModel(
    turnCount: Int, longTailCount: Int = 0
  ) -> HarnessStreamModel {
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
    let longTail = (0..<longTailCount).map { index in
      HarnessEntry.message(
        text: (0..<(40 + index * 15)).map { "長い回答 \(index) の段落 \($0) です。" }
          .joined(separator: "\n\n"))
    }
    return HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: [liveScrollSummary(state: .working)],
      entriesBySession: ["s1": entries + longTail],
      previewNow: Date(timeIntervalSince1970: 1_700_000_042))
  }

  func awaitKeyboardScroll(
    _ window: NSWindow, _ message: String, until condition: @escaping () -> Bool
  ) {
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return condition()
      }, timeout: Support.timeout, message)
  }

  /// 末尾への明示移動の要求が消費され、行の高さの確定に伴う移動のし直しが終わるまで待つ。
  func awaitBottomConvergence(_ window: NSWindow, _ model: HarnessStreamModel) {
    awaitKeyboardScroll(window, "末尾への収束が終わる") {
      model.sessionStates["s1"]?.scrollRequest == nil
        && model.scrollTracker(for: "s1").scrollLatch?.isConvergingToBottom == false
    }
  }

  func settleKeyboardScroll(_ window: NSWindow, turns: Int = 4) {
    for _ in 0..<turns { flush(window) }
  }
}

private final class FlippedDocumentView: NSView {
  override var isFlipped: Bool { true }
}
