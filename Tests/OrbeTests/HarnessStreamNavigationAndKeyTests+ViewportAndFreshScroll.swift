import AppKit
import Observation
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

private struct ResizableStreamHost: View {
  let model: HarnessStreamModel
  @Bindable var layout: ResizableStreamLayout

  var body: some View {
    VStack(spacing: 0) {
      if layout.topInsetHeight > 0 { Color.clear.frame(height: layout.topInsetHeight) }
      HarnessSessionStreamView(data: model.makeSessionStreamData(), liveStream: model)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      if layout.bottomInsetHeight > 0 { Color.clear.frame(height: layout.bottomInsetHeight) }
    }
    .frame(width: 420, height: layout.totalHeight)
  }
}

@MainActor
@Observable
private final class ResizableStreamLayout {
  var totalHeight: CGFloat
  var topInsetHeight: CGFloat = 0
  var bottomInsetHeight: CGFloat = 0
  init(totalHeight: CGFloat) { self.totalHeight = totalHeight }
}

extension HarnessStreamNavigationAndKeyTests {
  func testFreshLongFirstInputFollowsBottomAndReturnToDraftResetsScrollState() throws {
    let presentation = DesignSceneFixtures.harnessDraftPresentation(
      kind: .claude, available: Set(HarnessAgentKind.allCases))
    let longInput = (0..<24).map { "初回長文プロンプト行 \($0): 1 画面を大きく超える依頼内容" }
      .joined(separator: "\n")
    let model = HarnessStreamModel.preview(
      screenMode: .draft(banner: nil),
      previewNow: Date(timeIntervalSince1970: 1_700_000_042),
      fresh: .init(presentation: presentation))

    try assertFreshConnectingFollowsBottomAndFirstTurnKeepsFollowing(
      model: model, presentation: presentation, longInput: longInput)
    assertReturnToDraftResetsScrollTrackersAndRequests(model: model, presentation: presentation)
  }

  func testBottomPinFollowsNonUserViewportShrinkWithoutFlickerAndGuardsUnpinned() throws {
    try assertViewportShrinkFollowsBottomWithoutFlicker(
      entries: makeScrollBoundaryEntries(messageCount: 16))
    try assertViewportShrinkFollowsBottomWithoutFlicker(entries: Self.mixedHeightEntries)
    try assertUnpinnedViewportShrinkPreservesReadingPosition()
    try assertExpandingViewportShrinkDoesNotForceFollow()
  }

  func testBottomConvergenceStopsImmediatelyOnStreamReset() {
    let document = FlippedLatchDocumentView(frame: NSRect(x: 0, y: 0, width: 100, height: 1_000))
    let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 100, height: 400))
    scrollView.documentView = document
    let latch = BottomReachLatch()
    latch.attachScrollView(scrollView)
    latch.awaitsLiveInlineAppear = true
    var moves = 0
    var settled: [Bool] = []
    latch.convergeToBottom(
      move: {
        moves += 1
        scrollView.contentView.scroll(
          to: NSPoint(x: 0, y: document.frame.height - scrollView.contentView.bounds.height))
        document.setFrameSize(NSSize(width: 100, height: document.frame.height + 500))
      },
      onSettled: { settled.append($0) })

    nextTurn()
    XCTAssertEqual(moves, 1, "前提: 収束中であり 1 回目の追従移動が走った")
    XCTAssertTrue(latch.isConvergingToBottom)
    XCTAssertTrue(latch.awaitsLiveInlineAppear)
    XCTAssertTrue(latch.isSuppressingUnpinReport)

    latch.beginIntent(.streamReset)
    XCTAssertFalse(latch.isConvergingToBottom, "streamReset 調停で下端収束を同期的に即時打ち切る")
    XCTAssertFalse(latch.awaitsLiveInlineAppear, "streamReset 調停で進行中表示の出現待ちも即時解除する")
    XCTAssertFalse(latch.isSuppressingUnpinReport, "打ち切り後は離脱報告の抑止を解除する")
    nextTurn()
    XCTAssertEqual(moves, 1, "打ち切り後は追加移動しない")
    XCTAssertEqual(settled, [], "打ち切り時は onSettled を呼ばない")
  }

  func testBottomConvergenceResetsStabilityWhenLayoutGeometryChanges() {
    let document = FlippedLatchDocumentView(frame: NSRect(x: 0, y: 0, width: 100, height: 1_000))
    let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 100, height: 400))
    scrollView.documentView = document
    scrollView.contentView.scroll(to: NSPoint(x: 0, y: 600))
    let latch = BottomReachLatch()
    latch.attachScrollView(scrollView)
    var moves = 0
    var settled: [Bool] = []
    latch.convergeToBottom(
      move: {
        moves += 1
        scrollView.contentView.scroll(
          to: NSPoint(x: 0, y: document.frame.height - scrollView.contentView.bounds.height))
      },
      onSettled: { settled.append($0) })

    for _ in 0..<5 {
      latch.layoutGeometryDidChange()
      nextTurn()
    }
    XCTAssertTrue(latch.isConvergingToBottom, "レイアウト寸法が変わり続ける間は早計に収束確定しない")
    XCTAssertEqual(settled, [])

    scrollView.setFrameSize(NSSize(width: 100, height: 200))
    latch.layoutGeometryDidChange()
    pumpMain(until: { !latch.isConvergingToBottom }, timeout: Support.timeout)
    XCTAssertGreaterThanOrEqual(moves, 1, "収束継続中のビューポート縮小で下端へ再追従する")
    XCTAssertTrue(isAtBottom(scrollView))
    XCTAssertEqual(settled, [true])
  }

  private func assertFreshConnectingFollowsBottomAndFirstTurnKeepsFollowing(
    model: HarnessStreamModel,
    presentation: HarnessDraftPresentation,
    longInput: String
  ) throws {
    var connecting = HarnessStreamModel.PreviewSource(
      screenMode: .stream(banner: nil), cwd: "/Users/demo/orbe", sessions: [],
      entriesBySession: [:], pendingBySession: [:], activeGroupsByParent: [:], inquiries: [],
      waitsBySession: [:], previewNow: Date(timeIntervalSince1970: 1_700_000_042))
    connecting.draftPresentation = presentation
    connecting.isFreshConnecting = true
    connecting.pendingFirstInput = .composer(longInput)
    model.previewSource = connecting
    model.reloadAll()

    let tracker = model.scrollTracker(for: "s1")
    XCTAssertTrue(tracker.isPinnedToBottom)
    XCTAssertFalse(tracker.awaitsInitialBottomMeasurement)
    XCTAssertEqual(
      model.sessionStates["s1"]?.scrollRequest?.targetId, HarnessSessionStreamView.bottomAnchorId)

    let (window, scrollView) = try mountStreamScrollWindow(model: model)
    defer { window.contentView = nil }
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return model.sessionStates["s1"]?.scrollRequest == nil
          && self.isAtBottom(scrollView)
          && tracker.isNearBottom == true
      },
      timeout: Support.timeout, "1 画面超の初回入力でも末尾固定アンカーへ追従する")
    XCTAssertTrue(tracker.isPinnedToBottom, "長文初回入力の初回実測で下端ピンが解除されない")
    XCTAssertFalse(model.showsComposerLiveStatus)

    let working = liveScrollSummary(state: .working)
    model.previewSource = HarnessStreamModel.PreviewSource(
      screenMode: .stream(banner: nil), cwd: "/Users/demo/orbe", sessions: [working],
      entriesBySession: [
        "s1": [
          .delivered(items: [
            HarnessDeliveredItem(kind: .human, summary: "長文", shown: longInput)
          ]),
          .message(text: "1 ターン目の回答"),
        ]
      ],
      pendingBySession: [:], activeGroupsByParent: [:], inquiries: [], waitsBySession: [:],
      isLiveOverride: true, hasRunningTurn: true,
      previewNow: Date(timeIntervalSince1970: 1_700_000_042))
    model.handleBodyChange(.hubEvent(.entriesAppended(sessionId: "s1", entries: [])))
    XCTAssertEqual(
      model.sessionStates["s1"]?.scrollRequest?.targetId, HarnessSessionStreamView.bottomAnchorId,
      "1 ターン目の回答追記へ自動追従する")
  }

  private func assertReturnToDraftResetsScrollTrackersAndRequests(
    model: HarnessStreamModel,
    presentation: HarnessDraftPresentation
  ) {
    let tracker = model.scrollTracker(for: "s1")
    tracker.isPinnedToBottom = false
    tracker.lastJumpedTurnIndex = 0
    model.toggleLogExpanded("dummy-log")
    XCTAssertNotNil(model.sessionStates["s1"]?.layoutSettleRequest)

    var backToDraft = HarnessStreamModel.PreviewSource(
      screenMode: .draft(banner: nil), cwd: "/Users/demo/orbe", sessions: [],
      entriesBySession: [:], pendingBySession: [:], activeGroupsByParent: [:], inquiries: [],
      waitsBySession: [:], previewNow: Date(timeIntervalSince1970: 1_700_000_042))
    backToDraft.draftPresentation = presentation
    model.previewSource = backToDraft
    model.reloadAll()

    XCTAssertTrue(tracker.isPinnedToBottom, "ドラフト復帰で下端ピンが true に初期化される")
    XCTAssertNil(tracker.lastJumpedTurnIndex, "ドラフト復帰でジャンプカーソルが初期化される")
    XCTAssertNil(model.sessionStates["s1"]?.layoutSettleRequest, "ドラフト復帰で未精算要求が初期化される")
    XCTAssertNil(model.sessionStates["s1"]?.scrollRequest)
  }

  private static let mixedHeightEntries: [HarnessEntry] = {
    let bodies = [
      "短い回答",
      "折り返しで高さが増える長さの段落を置く。見積もりの高さと実際の高さを食い違わせるため、続けて書く。\n\n次の段落",
      "コードの回答\n\n```\nlet a = 1\nlet b = 2\n```",
      "- 項目 1\n- 項目 2\n- 項目 3",
    ]
    return [.delivered(items: [HarnessDeliveredItem(kind: .human, summary: "発話", shown: "発話")])]
      + (0..<16).map { .message(text: "\($0) " + bodies[$0 % bodies.count]) }
  }()

  private func assertViewportShrinkFollowsBottomWithoutFlicker(entries: [HarnessEntry]) throws {
    let working = liveScrollSummary(state: .working)
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: [working],
      entriesBySession: ["s1": entries],
      previewNow: Date(timeIntervalSince1970: 1_700_000_042))
    let layout = ResizableStreamLayout(totalHeight: 320)
    let mounted = try mountResizableStreamWindow(model: model, layout: layout)
    let (window, scrollView) = mounted
    defer { window.contentView = nil }

    let tracker = model.scrollTracker(for: "s1")
    model.scrollToBottom(in: "s1")
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return model.sessionStates["s1"]?.scrollRequest == nil
          && self.isAtBottom(scrollView)
          && tracker.isNearBottom == true
      },
      timeout: Support.timeout, "高さ 320pt で最下部ピンを確立する")
    nextTurn()
    flush(window)

    assertViewportShrinkStep(
      model: model, mounted: mounted, expectedMaxHeight: 181, reason: "ウィンドウ縦縮小"
    ) {
      layout.totalHeight = 180
      window.setContentSize(NSSize(width: 420, height: 180))
    }

    assertViewportShrinkStep(
      model: model, mounted: mounted, expectedMaxHeight: 97, reason: "バナー出現と入力欄伸長"
    ) {
      layout.topInsetHeight = 44
      layout.bottomInsetHeight = 40
    }
  }

  private func assertViewportShrinkStep(
    model: HarnessStreamModel,
    mounted: (window: OffscreenOrbeWindowFake, scrollView: NSScrollView),
    expectedMaxHeight: CGFloat,
    reason: String,
    shrink: () -> Void
  ) {
    let (window, scrollView) = mounted
    let flippedToShown = LockedBox(false)
    withObservationTracking {
      _ = model.showsComposerLiveStatus
    } onChange: {
      flippedToShown.set(true)
    }
    shrink()
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return scrollView.bounds.height <= expectedMaxHeight && self.isAtBottom(scrollView)
      },
      timeout: Support.timeout, "\(reason) で下端へ追従する")
    awaitBottomConvergence(window, model)
    flush(window)
    nextTurn()
    XCTAssertTrue(isAtBottom(scrollView), "\(reason) 後も最下端にいる")
    XCTAssertTrue(model.scrollTracker(for: "s1").isPinnedToBottom, "\(reason) で下端ピンを維持する")
    XCTAssertFalse(model.showsComposerLiveStatus, "\(reason) でコンポーザー上段が誤表示されない")
    XCTAssertFalse(flippedToShown.get(), "\(reason) の途中でコンポーザー上段が 1 フレームもチラつかない")
  }

  private func assertUnpinnedViewportShrinkPreservesReadingPosition() throws {
    let working = liveScrollSummary(state: .working)
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: [working],
      entriesBySession: ["s1": makeScrollBoundaryEntries(messageCount: 16)],
      previewNow: Date(timeIntervalSince1970: 1_700_000_042))
    let layout = ResizableStreamLayout(totalHeight: 320)
    let (window, scrollView) = try mountResizableStreamWindow(model: model, layout: layout)
    defer { window.contentView = nil }

    let tracker = model.scrollTracker(for: "s1")
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return tracker.isNearBottom == false && !tracker.isPinnedToBottom
      },
      timeout: Support.timeout, "先頭付近（ピン解除状態）でマウントされる")

    layout.totalHeight = 160
    window.setContentSize(NSSize(width: 420, height: 160))
    flush(window)
    nextTurn()
    flush(window)
    nextTurn()
    XCTAssertFalse(isAtBottom(scrollView), "ピン解除済みではビューポート縮小しても最下端へ強制追従しない")
    XCTAssertFalse(tracker.isPinnedToBottom)
    XCTAssertTrue(model.showsComposerLiveStatus)
  }

  private func assertExpandingViewportShrinkDoesNotForceFollow() throws {
    let working = liveScrollSummary(state: .working)
    let longOutput = (0..<24).map { "expand-shrink-\($0)" }.joined(separator: "\n")
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: [working],
      entriesBySession: [
        "s1": makeScrollBoundaryEntries(messageCount: 12)
          + [
            .tool(
              HarnessToolEntry(
                id: "t-exp-shrink", title: "exp.log", kind: "execute", status: .completed,
                content: [], output: longOutput))
          ]
      ],
      previewNow: Date(timeIntervalSince1970: 1_700_000_042))
    let layout = ResizableStreamLayout(totalHeight: 320)
    let (window, scrollView) = try mountResizableStreamWindow(model: model, layout: layout)
    defer { window.contentView = nil }

    model.scrollToBottom(in: "s1")
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return model.sessionStates["s1"]?.scrollRequest == nil
          && self.isAtBottom(scrollView)
          && model.scrollTracker(for: "s1").isNearBottom == true
      },
      timeout: Support.timeout, "最下部ピンを確立する")
    awaitBottomConvergence(window, model)
    flush(window)

    // ビューポート縮小収束中にログ展開が始まれば、調停により同期的に即打ち切る
    let latch = try XCTUnwrap(model.scrollTracker(for: "s1").scrollLatch)
    layout.totalHeight = 220
    window.setContentSize(NSSize(width: 420, height: 220))
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return latch.isConvergingToBottom
      },
      timeout: Support.timeout, "前提: ビューポート縮小で下端収束中")

    let groupId = try XCTUnwrap(model.displayedItems.workGroups.last?.id)
    model.toggleLogExpanded(groupId)
    XCTAssertFalse(model.canAutoFollowBottom(in: "s1"), "展開精算中は自動追従をブロックする")
    XCTAssertFalse(latch.isConvergingToBottom, "ログ展開開始で縮小収束を同期的に即時打ち切る")
    XCTAssertEqual(
      model.sessionStates["s1"]?.layoutSettleRequest?.kind, .expand,
      "展開精算待ちの状態を維持したままビューポート縮小へ進む")

    layout.topInsetHeight = 44
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return model.sessionStates["s1"]?.layoutSettleRequest == nil
          && !self.isAtBottom(scrollView)
      },
      timeout: Support.timeout, "展開精算中のビューポート縮小では最下端へ強制追従しない")
    XCTAssertFalse(model.scrollTracker(for: "s1").isPinnedToBottom)
    XCTAssertTrue(model.showsComposerLiveStatus)
  }

  private func mountResizableStreamWindow(
    model: HarnessStreamModel,
    layout: ResizableStreamLayout
  ) throws -> (window: OffscreenOrbeWindowFake, scrollView: NSScrollView) {
    let window = OffscreenOrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 420, height: layout.totalHeight),
      styleMask: [.borderless], backing: .buffered, defer: false)
    let hosting = NSHostingView(
      rootView: ResizableStreamHost(model: model, layout: layout)
        .environment(\.localization, LocalizationStore(language: .ja))
        .environment(\.chromeFontResolver, ChromeFontResolver()))
    window.contentView = hosting
    placeOffscreen(window)
    flush(window)
    var found: NSScrollView?
    func find(_ view: NSView) {
      if let sv = view as? NSScrollView {
        found = sv
        return
      }
      for sub in view.subviews where found == nil { find(sub) }
    }
    find(hosting)
    return (window, try XCTUnwrap(found))
  }
}

private final class FlippedLatchDocumentView: NSView {
  override var isFlipped: Bool { true }
}
