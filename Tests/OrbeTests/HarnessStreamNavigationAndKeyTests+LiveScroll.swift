import AppKit
import Observation
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

struct ObservedSessionStreamHost: View {
  let model: HarnessStreamModel

  var body: some View {
    HarnessSessionStreamView(data: model.makeSessionStreamData(), liveStream: model)
  }
}

extension HarnessStreamNavigationAndKeyTests {
  /// 稼働中セッションの実スクロール往復で、最下部表示中はコンポーザー上段の進行中行が非表示、
  /// 上スクロール離脱時にのみ表示へ転じ、`jumpToBottom()` で最下部へ復帰すると再び消えることを守る。
  func testLiveStreamScrollAwayShowsComposerLiveStatusAndJumpToBottomHidesIt() throws {
    let sessions = [
      HarnessStreamSessionSummary(
        id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
        model: "claude-opus-4-6", state: .working)
    ]
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: sessions,
      entriesBySession: ["s1": makeScrollBoundaryEntries(messageCount: 16)],
      previewNow: Date(timeIntervalSince1970: 1_700_000_042))
    let tracker = model.scrollTracker(for: "s1")

    let (window, scrollView) = try mountStreamScrollWindow(model: model)
    defer { window.contentView = nil }

    // 1. 最下部到達時はコンポーザー上段の進行中行は非表示。
    model.updateBottomPin(true, in: "s1")
    requestAutoFollow(model)
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return model.sessionStates["s1"]?.scrollRequest == nil
          && self.isAtBottom(scrollView)
          && tracker.isNearBottom == true
      },
      timeout: Support.timeout, "最下部へ到達する")
    nextTurn()
    flush(window)
    nextTurn()
    XCTAssertTrue(tracker.isPinnedToBottom, "前提: 下端ピン有効状態から上スクロール離脱を検証する")
    XCTAssertFalse(model.showsComposerLiveStatus, "最下部表示中はコンポーザー上段の進行中行を出さない")
    XCTAssertFalse(tracker.visibleItemIDs.isEmpty, "ビューの可視通知が表示中の項目として届く")

    // 2. 手動で十分上へスクロールして離脱するとコンポーザー上段の進行中行が現れる。
    scrollManuallyUp(scrollView: scrollView, window: window)
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return !self.isAtBottom(scrollView) && model.showsComposerLiveStatus
      },
      timeout: Support.timeout, "上スクロール離脱でコンポーザー上段の進行中行が現れる")
    XCTAssertFalse(tracker.isPinnedToBottom)

    // 3. jumpToBottom() で最下部へ復帰すると再びコンポーザー上段の進行中行が消える。
    model.jumpToBottom()
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return self.isAtBottom(scrollView) && !model.showsComposerLiveStatus
      },
      timeout: Support.timeout, "jumpToBottom() で最下部へ復帰しコンポーザー上段が消える")
    XCTAssertTrue(tracker.isPinnedToBottom)
  }

  private func scrollManuallyUp(scrollView: NSScrollView, window: NSWindow) {
    sendTrackpadScroll(to: scrollView, dy: 0, phase: .began)
    for _ in 0..<16 {
      if !isAtBottom(scrollView) { break }
      let beforeY = scrollView.documentVisibleRect.origin.y
      if beforeY <= 0 { break }
      sendTrackpadScroll(to: scrollView, dy: 60, phase: .changed)
      pumpMain(
        until: {
          window.contentView?.layoutSubtreeIfNeeded()
          return scrollView.documentVisibleRect.origin.y < beforeY
        },
        timeout: Support.timeout, "上方向スクロールが次フレームで反映される")
    }
    sendTrackpadScroll(to: scrollView, dy: 0, phase: .ended)
    flush(window)
  }

  /// 同一セッション内で末尾進行中行が非表示→表示へ転じたときだけ下端ピン自動追従を発行し、
  /// セッション切替時の表示やピン解除中は発行しないこと、および非ストリーム画面での `jumpToBottom()` 抑止を守る。
  func testApplyLiveActivityAutoScrollsOnlyOnSameSessionAppearAndJumpToBottomGuardsNonStream()
    throws
  {
    let idleRoot = HarnessStreamSessionSummary(
      id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
      model: "claude-opus-4-6", state: .idle)
    let workingChild = HarnessStreamSessionSummary(
      id: "s2", seq: 2, kind: .codex, parentId: "s1", role: "worker", roleSource: .user,
      model: "gpt-5.4", state: .working)
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: [idleRoot, workingChild],
      entriesBySession: ["s1": [.message(text: "親")], "s2": [.message(text: "子")]])
    let active = HarnessStreamLiveActivity(
      mode: .active(phase: .waitingResponse, tool: nil, thoughtExcerpt: nil, startedAt: nil),
      displayedPhase: .waitingResponse)

    // 1. セッション切替で稼働中セッションへ移る経路（allowsAutoScrollOnAppear: false）では自動追従しない。
    model.inspectSession("s2")
    XCTAssertTrue(model.liveActivity.showsInline)
    XCTAssertNil(model.sessionStates["s2"]?.scrollRequest, "セッション切替では自動追従要求を発行しない")

    // 2. 同一セッション内で非表示→表示へ転じると下端ピン中のみ bottomAnchorId へ追従要求を出す。
    model.inspectSession(nil)
    model.updateNearBottom(true, in: "s1")
    XCTAssertFalse(model.liveActivity.showsInline)
    model.applyLiveActivity(active)
    let appearReq = try XCTUnwrap(model.sessionStates["s1"]?.scrollRequest)
    XCTAssertEqual(appearReq.targetId, HarnessSessionStreamView.bottomAnchorId)
    XCTAssertEqual(appearReq.anchor, .bottom)
    XCTAssertFalse(appearReq.animated)
    model.consumeScrollRequest(serial: appearReq.serial, in: "s1")

    // 既に表示中のフェーズ更新では再発行しない。
    model.applyLiveActivity(
      HarnessStreamLiveActivity(
        mode: .active(phase: .streaming, tool: nil, thoughtExcerpt: nil, startedAt: nil),
        displayedPhase: .streaming))
    XCTAssertNil(model.sessionStates["s1"]?.scrollRequest)

    // ピン解除中は非表示→表示へ転じても追従要求を出さない。
    model.applyLiveActivity(.hidden)
    model.updateBottomPin(false, in: "s1")
    model.applyLiveActivity(active)
    XCTAssertNil(model.sessionStates["s1"]?.scrollRequest, "ピン解除中は出現追従しない")

    // 3. 非ストリーム画面（.draft / .statePanel）では jumpToBottom() が何もしない。
    for nonStreamMode in [HarnessStreamScreenMode.draft(banner: nil), .statePanel(.dormant)] {
      let other = HarnessStreamModel.preview(screenMode: nonStreamMode)
      other.jumpToBottom()
      XCTAssertNil(other.sessionStates[other.activeDisplayedSessionId]?.scrollRequest)
    }
  }

  /// 実 `HarnessSessionStreamView` でのスクロール調停を守る:
  /// 1. 1 画面未満の短い稼働ストリームへ初回追従しても未計測による誤離脱を起こさない
  /// 2. 同一マウント内で末尾進行中行が非表示→表示へ転じたとき下端ピン中なら追従し誤離脱へチラつかない
  /// 3. 最下部で作業まとめ行を展開したときは自動スクロールせず閲覧位置を保ち自然に離脱へ移る
  /// 4. 初回マウント時点で既に稼働中の長いセッションは勝手に最下端へ引き戻さない
  func testLiveInlineAppearFollowsBottomPinWhileInitialMountAndLogExpandDoNotForceScroll() throws {
    let working = liveScrollSummary(state: .working)
    let idle = liveScrollSummary(state: .idle)
    try assertShortStreamInitialFollowDoesNotFalseUnpin(session: working)
    try assertLiveInlineAppearAndLogExpand(idleSession: idle)
    try assertInitialActiveLongStreamDoesNotAutoJump(session: working)
  }

  private func assertShortStreamInitialFollowDoesNotFalseUnpin(
    session: HarnessStreamSessionSummary
  ) throws {
    let shortModel = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: [session],
      entriesBySession: ["s1": [.message(text: "短い回答")]],
      previewNow: Date(timeIntervalSince1970: 1_700_000_042))
    requestAutoFollow(shortModel)
    let (shortWindow, _) = try mountStreamScrollWindow(model: shortModel)
    defer { shortWindow.contentView = nil }
    pumpMain(
      until: {
        shortWindow.contentView?.layoutSubtreeIfNeeded()
        return shortModel.sessionStates["s1"]?.scrollRequest == nil
          && shortModel.scrollTracker(for: "s1").isNearBottom == true
      },
      timeout: Support.timeout, "短いストリームで初回追従要求が消費され下端到達が計測される")
    nextTurn()
    flush(shortWindow)
    nextTurn()
    XCTAssertFalse(
      shortModel.showsComposerLiveStatus,
      "1 画面未満の短いストリームで初回追従直後にコンポーザー上段が誤表示されない")
    XCTAssertTrue(
      shortModel.scrollTracker(for: "s1").isPinnedToBottom,
      "1 画面未満の短いストリームは初回下端内のため下端ピンを維持する")
  }

  private func assertLiveInlineAppearAndLogExpand(
    idleSession: HarnessStreamSessionSummary
  ) throws {
    let longOutput = (0..<24).map { "log-line-\($0)" }.joined(separator: "\n")
    let entries =
      makeScrollBoundaryEntries(messageCount: 14)
      + [
        .tool(
          HarnessToolEntry(
            id: "t-expand", title: "build.log", kind: "execute", status: .completed, content: [],
            output: longOutput))
      ]
    let liveModel = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: [idleSession],
      entriesBySession: ["s1": entries],
      previewNow: Date(timeIntervalSince1970: 1_700_000_042))
    let (liveWindow, liveScroll) = try mountStreamScrollWindow(model: liveModel)
    defer { liveWindow.contentView = nil }
    liveModel.updateBottomPin(true, in: "s1")
    requestAutoFollow(liveModel)
    pumpMain(
      until: {
        liveWindow.contentView?.layoutSubtreeIfNeeded()
        return liveModel.sessionStates["s1"]?.scrollRequest == nil
          && self.isAtBottom(liveScroll)
          && liveModel.scrollTracker(for: "s1").isNearBottom == true
      },
      timeout: Support.timeout, "非稼働状態で最下部ピンを確立する")

    XCTAssertFalse(liveModel.showsComposerLiveStatus, "前提: 出現追従前はコンポーザー上段が非表示")
    let flippedToShown = LockedBox(false)
    withObservationTracking {
      _ = liveModel.showsComposerLiveStatus
    } onChange: {
      flippedToShown.set(true)
    }
    liveModel.applyLiveActivity(
      HarnessStreamLiveActivity(
        mode: .active(phase: .waitingResponse, tool: nil, thoughtExcerpt: nil, startedAt: nil),
        displayedPhase: .waitingResponse))
    pumpMain(
      until: {
        liveWindow.contentView?.layoutSubtreeIfNeeded()
        return liveModel.sessionStates["s1"]?.scrollRequest == nil && self.isAtBottom(liveScroll)
      },
      timeout: Support.timeout, "末尾進行中行の出現に伴って最下端へ追従する")
    flush(liveWindow)
    nextTurn()
    XCTAssertTrue(isAtBottom(liveScroll))
    let docHeight = try XCTUnwrap(liveScroll.documentView).bounds.height
    let remaining = docHeight - liveScroll.documentVisibleRect.maxY
    XCTAssertLessThanOrEqual(
      remaining, 2,
      "末尾進行中行の出現後に下端外へ見切れず最下端まで追従する")
    XCTAssertFalse(liveModel.showsComposerLiveStatus, "出現追従でコンポーザー上段へ誤離脱しない")
    XCTAssertFalse(flippedToShown.get(), "出現追従の途中で一瞬でもコンポーザー上段がチラつかない")

    try assertLogExpandUnpinsAndBlocksFollow(
      model: liveModel, scrollView: liveScroll, window: liveWindow)
  }

  private func assertLogExpandUnpinsAndBlocksFollow(
    model: HarnessStreamModel,
    scrollView: NSScrollView,
    window: NSWindow
  ) throws {
    let groupId = try XCTUnwrap(model.displayedItems.workGroups.last?.id)
    model.toggleLogExpanded(groupId)
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return !self.isAtBottom(scrollView) && model.showsComposerLiveStatus
      },
      timeout: Support.timeout, "ログ展開時は最下端へ引き戻さず自然に離脱表示へ移る")
    XCTAssertFalse(
      model.scrollTracker(for: "s1").isPinnedToBottom,
      "ログ展開で下端外へ出た場合は下端ピンを解除して閲覧位置を保つ")
    model.handleBodyChange(.hubEvent(.entriesAppended(sessionId: "s1", entries: [])))
    XCTAssertNil(model.sessionStates["s1"]?.scrollRequest, "ログ展開のピン解除後は後続追記でも最下端へ引き戻さない")
    XCTAssertFalse(isAtBottom(scrollView))
    XCTAssertTrue(model.showsComposerLiveStatus)
  }

  private func assertInitialActiveLongStreamDoesNotAutoJump(
    session: HarnessStreamSessionSummary
  ) throws {
    let entries = makeScrollBoundaryEntries(messageCount: 16)
    let initialActiveModel = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: [session],
      entriesBySession: ["s1": entries],
      previewNow: Date(timeIntervalSince1970: 1_700_000_042))
    let (initialWindow, initialScroll) = try mountStreamScrollWindow(model: initialActiveModel)
    defer { initialWindow.contentView = nil }
    pumpMain(
      until: {
        initialWindow.contentView?.layoutSubtreeIfNeeded()
        return initialActiveModel.scrollTracker(for: "s1").isNearBottom != nil
      },
      timeout: Support.timeout, "初回マウントのスクロール位置が計測される")
    XCTAssertFalse(isAtBottom(initialScroll), "初回マウント時点で既稼働の長いセッションを勝手に最下端へ飛ばさない")
    XCTAssertTrue(initialActiveModel.showsComposerLiveStatus)
    XCTAssertFalse(
      initialActiveModel.scrollTracker(for: "s1").isPinnedToBottom,
      "初回描画が下端外の長い稼働セッションは下端ピンを解除して閲覧位置を保つ")
    initialActiveModel.previewSource = HarnessStreamModel.PreviewSource(
      screenMode: .stream(banner: nil), cwd: "/Users/demo/orbe", sessions: [session],
      entriesBySession: ["s1": entries], pendingBySession: ["s1": [.message(text: "伸長回答")]],
      activeGroupsByParent: [:], inquiries: [], waitsBySession: [:],
      previewNow: Date(timeIntervalSince1970: 1_700_000_042))
    initialActiveModel.handleBodyChange(.hubEvent(.entriesAppended(sessionId: "s1", entries: [])))
    initialActiveModel.handleBodyChange(.hubEvent(.pendingChanged(sessionId: "s1")))
    XCTAssertNil(
      initialActiveModel.sessionStates["s1"]?.scrollRequest,
      "初回下端外のピン解除後は追記や進行中回答伸長でも閲覧位置を奪わない")
    XCTAssertFalse(isAtBottom(initialScroll))
    XCTAssertTrue(initialActiveModel.showsComposerLiveStatus)
  }

  func mountStreamScrollWindow(
    model: HarnessStreamModel, height: CGFloat = 140, reduceMotion: Bool = false,
    textZoom: HarnessTextZoom? = nil
  ) throws -> (OffscreenOrbeWindowFake, NSScrollView) {
    let window = OffscreenOrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 420, height: height),
      styleMask: [.borderless], backing: .buffered, defer: false)
    let hosting = NSHostingView(
      rootView: ObservedSessionStreamHost(model: model)
        .frame(width: 420, height: height)
        .environment(\.localization, LocalizationStore(language: .ja))
        .environment(\.chromeFontResolver, ChromeFontResolver())
        .environment(\.harnessTextZoom, textZoom)
        .environment(\._accessibilityReduceMotion, reduceMotion))
    window.contentView = hosting
    placeOffscreen(window)
    flush(window)
    return (window, try XCTUnwrap(findScrollView(in: hosting)))
  }

  private func findScrollView(in view: NSView) -> NSScrollView? {
    if let sv = view as? NSScrollView { return sv }
    for sub in view.subviews {
      if let found = findScrollView(in: sub) { return found }
    }
    return nil
  }

  /// 自動追従と同じ経路の末尾移動を要求する。
  func requestAutoFollow(_ model: HarnessStreamModel) {
    model.requestScroll(
      to: HarnessSessionStreamView.bottomAnchorId, anchor: .bottom, animated: false,
      origin: .autoFollow, in: "s1")
  }

  func liveScrollSummary(state: HarnessSessionState) -> HarnessStreamSessionSummary {
    HarnessStreamSessionSummary(
      id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
      model: "claude-opus-4-6", state: state)
  }
}
