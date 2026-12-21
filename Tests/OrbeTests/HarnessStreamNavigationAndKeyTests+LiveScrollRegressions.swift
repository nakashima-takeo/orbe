import AppKit
import Observation
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// 下端追従の保留中割り込み・離脱中送信のチラつき防止・`allowsAutoScrollOnAppear: false` 非バイパス・
/// セッション切替初回下端外およびログ展開ピン解除の境界を守る。
extension HarnessStreamNavigationAndKeyTests {
  /// 下端追従の保留中に手動スクロール開始・終了、または非 `bottomAnchorId` スクロール要求（ターンジャンプ）が
  /// 割り込んでも `isNearBottom` が `true` に張り付かず `showsComposerLiveStatus` が正しく同期することを守る。
  func testPendingBottomFollowSyncsNearBottomOnManualScrollAndNonBottomScrollRequest() throws {
    try assertPendingBottomFollowInterruptedByManualScrollSyncsNearBottom()
    try assertPendingBottomFollowInterruptedByTurnJumpSyncsNearBottom()
  }

  /// 待機中の離脱状態（古い `isNearBottom == false`）から `submitComposer()` を呼んでも、
  /// 同期 `sessionsChanged` で `showsComposerLiveStatus` が 1 フレーム `true` にチラつかないことを守る。
  func testSubmitComposerFromOffBottomDoesNotFlickerComposerLiveStatus() throws {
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

    model.updateBottomPin(false, in: "s1")
    model.updateNearBottom(false, in: "s1")
    XCTAssertFalse(model.showsComposerLiveStatus, "前提: 待機中の離脱状態では非表示")

    let flippedToShown = LockedBox(false)
    withObservationTracking {
      _ = model.showsComposerLiveStatus
    } onChange: {
      flippedToShown.set(true)
    }
    model.composer.updateDraftFromUser("!say second")
    model.submitComposer()
    XCTAssertFalse(
      flippedToShown.get(),
      "離脱中の送信で古い isNearBottom == false により showsComposerLiveStatus が 1 フレーム true にならない")
    XCTAssertFalse(model.showsComposerLiveStatus)
    XCTAssertTrue(model.scrollTracker(for: "s1").isPinnedToBottom)
    XCTAssertEqual(
      model.sessionStates["s1"]?.scrollRequest?.targetId, HarnessSessionStreamView.bottomAnchorId)
  }

  /// 同一セッション再投影等で `allowsAutoScrollOnAppear: false` が指定されたとき、
  /// ビュー側が末尾進行中行の出現を契機に自動スクロールをバイパスしないことを守る。
  func testAllowsAutoScrollOnAppearFalseIsNotBypassedByStreamView() throws {
    let idle = liveScrollSummary(state: .idle)
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: [idle],
      entriesBySession: ["s1": makeScrollBoundaryEntries(messageCount: 16)],
      previewNow: Date(timeIntervalSince1970: 1_700_000_042))
    let (window, scrollView) = try mountStreamScrollWindow(model: model)
    defer { window.contentView = nil }
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return model.scrollTracker(for: "s1").isNearBottom == false
      },
      timeout: Support.timeout, "先頭付近（下端外）で初期マウントされる")
    // 過去ログから未手動スクロールのまま再投影されるケースを再現するため、ピン有効のまま非表示→表示へ移す。
    model.updateBottomPin(true, in: "s1")
    XCTAssertFalse(model.liveActivity.showsInline)

    model.applyLiveActivity(
      HarnessStreamLiveActivity(
        mode: .active(phase: .waitingResponse, tool: nil, thoughtExcerpt: nil, startedAt: nil),
        displayedPhase: .waitingResponse),
      allowsAutoScrollOnAppear: false)
    flush(window)
    nextTurn()
    flush(window)
    nextTurn()

    XCTAssertTrue(model.liveActivity.showsInline)
    XCTAssertNil(model.sessionStates["s1"]?.scrollRequest)
    XCTAssertFalse(
      isAtBottom(scrollView),
      "allowsAutoScrollOnAppear: false の出現遷移でビュー側が最下端へ自動スクロールしない")
  }

  /// 長い稼働セッション切替の初回下端外・一括展開（`⌃O`）による下端外では下端ピンを解除して後続追記から
  /// 閲覧位置と `↓ 最新へ` を守り、対照として短いログ展開で下端内に収まる場合は下端ピンを維持することを守る。
  func testSessionSwitchExpandAllUnpinAndShortExpandPreservesBottomPin() throws {
    try assertSessionSwitchOffBottomUnpinsAndBlocksFollow()
    try assertShortLogExpandKeepsBottomPin()
    try assertExpandAllLogsUnpinsAndBlocksFollow()
  }

  /// 展開レイアウト精算前の窓では確定追記・進行中伸長による自動追従を抑止すること、および
  /// 下端追従の保留窓で既に下端外だった状態から展開しても `completeLayoutSettle(atBottom: false)` で
  /// ピン解除と離脱表示が同期することを守る。
  func testExpandSettleWindowBlocksAppendFollowAndSyncsSuppressedOffBottom() throws {
    try assertExpandSettleWindowBlocksAppendAndPendingFollow()
    try assertSuppressedOffBottomExpandUnpinsViaLayoutSettle()
  }

  private func assertPendingBottomFollowInterruptedByManualScrollSyncsNearBottom() throws {
    let working = liveScrollSummary(state: .working)
    let baseEntries = makeScrollBoundaryEntries(messageCount: 16)
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: [working],
      entriesBySession: ["s1": baseEntries],
      previewNow: Date(timeIntervalSince1970: 1_700_000_042))
    let tracker = model.scrollTracker(for: "s1")
    let (window, scrollView) = try mountStreamScrollWindow(model: model)
    defer { window.contentView = nil }

    try enterSuppressedOffBottomStateDuringBottomFollow(
      model: model, session: working, baseEntries: baseEntries, scrollView: scrollView,
      window: window)

    tracker.lastJumpedTurnIndex = 0
    sendTrackpadScroll(to: scrollView, dy: 60, phase: .began)
    flushSyncLayout(window)
    XCTAssertNil(
      tracker.lastJumpedTurnIndex,
      "保留中の手動スクロール開始（.interacting）で RunLoop を回さず同期に onUserScrollStart が呼ばれる")
    XCTAssertEqual(tracker.isNearBottom, false, "保留中の手動スクロール開始で isNearBottom が即座に同期する")
    XCTAssertTrue(model.showsComposerLiveStatus)
    sendTrackpadScroll(to: scrollView, dy: 60, phase: .changed)
    window.contentView?.layoutSubtreeIfNeeded()
    sendTrackpadScroll(to: scrollView, dy: 0, phase: .ended)
    flushSyncLayout(window)
    XCTAssertEqual(tracker.isNearBottom, false, "保留中の手動スクロール終了後も isNearBottom と離脱表示が同期する")
    XCTAssertTrue(model.showsComposerLiveStatus)
    XCTAssertFalse(tracker.isPinnedToBottom)
  }

  private func assertPendingBottomFollowInterruptedByTurnJumpSyncsNearBottom() throws {
    let working = liveScrollSummary(state: .working)
    let baseEntries =
      makeScrollBoundaryEntries(messageCount: 8)
      + [.delivered(items: [HarnessDeliveredItem(kind: .human, summary: "t1", shown: "ターン1")])]
      + (0..<8).map { HarnessEntry.message(text: "第2ターン \($0): 高さを稼ぐ本文") }
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: [working],
      entriesBySession: ["s1": baseEntries],
      previewNow: Date(timeIntervalSince1970: 1_700_000_042))
    let tracker = model.scrollTracker(for: "s1")
    let (window, scrollView) = try mountStreamScrollWindow(model: model)
    defer { window.contentView = nil }

    try enterSuppressedOffBottomStateDuringBottomFollow(
      model: model, session: working, baseEntries: baseEntries, scrollView: scrollView,
      window: window)

    model.jumpTurn(.previous)
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return model.sessionStates["s1"]?.scrollRequest == nil
          && tracker.isNearBottom == false
          && model.showsComposerLiveStatus
      },
      timeout: Support.timeout, "保留中の非 bottomAnchorId 要求で isNearBottom と離脱表示が同期する")
    XCTAssertFalse(tracker.isPinnedToBottom)
  }

  /// 最下部ピン状態から非アニメーション下端追従の保留窓へ入り、同一ターン内で非下端ジオメトリ変化を
  /// 抑止させた状態（実位置は下端外・SwiftUI 前回値は false・モデル `isNearBottom` は true）を作る。
  private func enterSuppressedOffBottomStateDuringBottomFollow(
    model: HarnessStreamModel, session: HarnessStreamSessionSummary, baseEntries: [HarnessEntry],
    scrollView: NSScrollView, window: NSWindow
  ) throws {
    let tracker = model.scrollTracker(for: "s1")
    model.updateBottomPin(true, in: "s1")
    model.requestScroll(
      to: HarnessSessionStreamView.bottomAnchorId, anchor: .bottom, animated: false, in: "s1")
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return model.sessionStates["s1"]?.scrollRequest == nil
          && self.isAtBottom(scrollView)
          && tracker.isNearBottom == true
      },
      timeout: Support.timeout, "最下部ピンを確立する")
    nextTurn()

    model.requestScroll(
      to: HarnessSessionStreamView.bottomAnchorId, anchor: .bottom, animated: false, in: "s1")
    flushSyncLayout(window)
    XCTAssertNil(
      model.sessionStates["s1"]?.scrollRequest, "前提: 非アニメーション下端追従要求が消費されて保留窓へ入る")
    let grown =
      baseEntries + (0..<24).map { HarnessEntry.message(text: "追記 \($0): 保留窓中に高さを大きく伸長する本文") }
    model.previewSource = HarnessStreamModel.PreviewSource(
      screenMode: .stream(banner: nil), cwd: "/Users/demo/orbe", sessions: [session],
      entriesBySession: ["s1": grown], pendingBySession: [:],
      activeGroupsByParent: [:], inquiries: [], waitsBySession: [:],
      previewNow: Date(timeIntervalSince1970: 1_700_000_042))
    model.rebuildCommittedForDisplayedSession()
    window.contentView?.needsLayout = true
    window.contentView?.layoutSubtreeIfNeeded()
    XCTAssertFalse(isAtBottom(scrollView), "前提: 保留窓中の伸長で実スクロール位置が下端外へ出ている")
    XCTAssertEqual(tracker.isNearBottom, true, "前提: 保留抑止によりモデル側の isNearBottom は true のまま")
  }

  /// RunLoop を回さずに SwiftUI のトランザクションとレイアウトを同期反映する。
  private func flushSyncLayout(_ window: NSWindow) {
    CATransaction.flush()
    window.contentView?.needsLayout = true
    window.contentView?.layoutSubtreeIfNeeded()
    CATransaction.flush()
  }

  private func assertSessionSwitchOffBottomUnpinsAndBlocksFollow() throws {
    let s1 = HarnessStreamSessionSummary(
      id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
      model: "claude-opus-4-6", state: .idle)
    let s2 = HarnessStreamSessionSummary(
      id: "s2", seq: 2, kind: .codex, parentId: "s1", role: "worker", roleSource: .user,
      model: "gpt-5.4", state: .working)
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: [s1, s2],
      entriesBySession: [
        "s1": [.message(text: "短い親")],
        "s2": makeScrollBoundaryEntries(messageCount: 16),
      ],
      previewNow: Date(timeIntervalSince1970: 1_700_000_042))
    let (window, _) = try mountStreamScrollWindow(model: model)
    defer { window.contentView = nil }

    model.inspectSession("s2")
    let s2Tracker = model.scrollTracker(for: "s2")
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return s2Tracker.isNearBottom == false && model.showsComposerLiveStatus
      },
      timeout: Support.timeout, "長い稼働子への切替初回が下端外として計測され離脱表示が出る")
    XCTAssertFalse(s2Tracker.isPinnedToBottom, "切替初回が下端外なら下端ピンを解除する")
    model.handleBodyChange(.hubEvent(.entriesAppended(sessionId: "s2", entries: [])))
    XCTAssertNil(model.sessionStates["s2"]?.scrollRequest, "切替初回ピン解除後の追記で最下端へ飛ばさない")
    XCTAssertTrue(model.showsComposerLiveStatus)
  }

  private func assertShortLogExpandKeepsBottomPin() throws {
    let working = liveScrollSummary(state: .working)
    let shortTool = HarnessToolEntry(
      id: "t-short", title: "ok", kind: "execute", status: .completed, content: [],
      output: "one-line")
    let shortModel = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: [working],
      entriesBySession: ["s1": [.tool(shortTool)]],
      previewNow: Date(timeIntervalSince1970: 1_700_000_042))
    let (shortWindow, _) = try mountStreamScrollWindow(model: shortModel)
    defer { shortWindow.contentView = nil }
    pumpMain(
      until: {
        shortWindow.contentView?.layoutSubtreeIfNeeded()
        return shortModel.scrollTracker(for: "s1").isNearBottom == true
      },
      timeout: Support.timeout, "短いストリームが下端内として計測される")
    let shortGroupId = try XCTUnwrap(shortModel.displayedItems.workGroups.first?.id)
    shortModel.toggleLogExpanded(shortGroupId)
    flush(shortWindow)
    nextTurn()
    XCTAssertTrue(
      shortModel.scrollTracker(for: "s1").isPinnedToBottom,
      "展開しても下端内に収まる短いログでは下端ピンを維持する")
    shortModel.handleBodyChange(.hubEvent(.entriesAppended(sessionId: "s1", entries: [])))
    XCTAssertEqual(
      shortModel.sessionStates["s1"]?.scrollRequest?.targetId,
      HarnessSessionStreamView.bottomAnchorId, "短いログ展開後も追記の自動追従が動く")
  }

  private func assertExpandAllLogsUnpinsAndBlocksFollow() throws {
    let working = liveScrollSummary(state: .working)
    let longOutput = (0..<24).map { "all-line-\($0)" }.joined(separator: "\n")
    let allTool = HarnessToolEntry(
      id: "t-all", title: "all.log", kind: "execute", status: .completed, content: [],
      output: longOutput)
    let longModel = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: [working],
      entriesBySession: ["s1": makeScrollBoundaryEntries(messageCount: 14) + [.tool(allTool)]],
      previewNow: Date(timeIntervalSince1970: 1_700_000_042))
    let (longWindow, longScroll) = try mountStreamScrollWindow(model: longModel)
    defer { longWindow.contentView = nil }
    longModel.updateBottomPin(true, in: "s1")
    longModel.requestScroll(
      to: HarnessSessionStreamView.bottomAnchorId, anchor: .bottom, animated: false, in: "s1")
    pumpMain(
      until: {
        longWindow.contentView?.layoutSubtreeIfNeeded()
        return longModel.sessionStates["s1"]?.scrollRequest == nil
          && self.isAtBottom(longScroll)
          && longModel.scrollTracker(for: "s1").isNearBottom == true
      },
      timeout: Support.timeout, "最下部ピンを確立する")
    longModel.toggleExpandAllLogs()
    pumpMain(
      until: {
        longWindow.contentView?.layoutSubtreeIfNeeded()
        return !self.isAtBottom(longScroll) && longModel.showsComposerLiveStatus
      },
      timeout: Support.timeout, "一括展開（⌃O）で下端外へ出て離脱表示が立つ")
    XCTAssertFalse(longModel.scrollTracker(for: "s1").isPinnedToBottom)
    longModel.handleBodyChange(.hubEvent(.entriesAppended(sessionId: "s1", entries: [])))
    XCTAssertNil(longModel.sessionStates["s1"]?.scrollRequest, "一括展開ピン解除後の追記で最下端へ引き戻さない")
  }

  private func assertExpandSettleWindowBlocksAppendAndPendingFollow() throws {
    let working = liveScrollSummary(state: .working)
    let longOutput = (0..<24).map { "settle-line-\($0)" }.joined(separator: "\n")
    let tool = HarnessToolEntry(
      id: "t-settle", title: "settle.log", kind: "execute", status: .completed, content: [],
      output: longOutput)
    let entries = makeScrollBoundaryEntries(messageCount: 12) + [.tool(tool)]
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: [working], entriesBySession: ["s1": entries],
      previewNow: Date(timeIntervalSince1970: 1_700_000_042))
    let (window, scrollView) = try mountStreamScrollWindow(model: model)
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

    let groupId = try XCTUnwrap(model.displayedItems.workGroups.last?.id)
    model.toggleLogExpanded(groupId)
    XCTAssertTrue(model.scrollTracker(for: "s1").isPinnedToBottom, "前提: レイアウト確定前はピン有効")
    XCTAssertEqual(model.sessionStates["s1"]?.layoutSettleRequest?.kind, .expand)

    // 展開精算前の窓で確定追記・進行中回答伸長が届いても自動追従要求を発行しない。
    model.handleBodyChange(.hubEvent(.entriesAppended(sessionId: "s1", entries: [])))
    XCTAssertNil(model.sessionStates["s1"]?.scrollRequest, "展開精算中の確定追記で自動追従しない")
    model.previewSource = HarnessStreamModel.PreviewSource(
      screenMode: .stream(banner: nil), cwd: "/Users/demo/orbe", sessions: [working],
      entriesBySession: ["s1": entries], pendingBySession: ["s1": [.message(text: "展開中の伸長")]],
      activeGroupsByParent: [:], inquiries: [], waitsBySession: [:],
      previewNow: Date(timeIntervalSince1970: 1_700_000_042))
    model.handleBodyChange(.hubEvent(.pendingChanged(sessionId: "s1")))
    XCTAssertNil(model.sessionStates["s1"]?.scrollRequest, "展開精算中の進行中伸長で自動追従しない")

    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return model.sessionStates["s1"]?.layoutSettleRequest == nil
          && !self.isAtBottom(scrollView)
      },
      timeout: Support.timeout, "展開精算完了後も最下端へ引き戻されず下端外を保つ")
    XCTAssertFalse(model.scrollTracker(for: "s1").isPinnedToBottom)
    XCTAssertTrue(model.showsComposerLiveStatus)
  }

  private func assertSuppressedOffBottomExpandUnpinsViaLayoutSettle() throws {
    let working = liveScrollSummary(state: .working)
    let tool = HarnessToolEntry(
      id: "t-suppressed", title: "suppressed.log", kind: "execute", status: .completed,
      content: [], output: (0..<12).map { "sup-\($0)" }.joined(separator: "\n"))
    let baseEntries = makeScrollBoundaryEntries(messageCount: 14) + [.tool(tool)]
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: [working], entriesBySession: ["s1": baseEntries],
      previewNow: Date(timeIntervalSince1970: 1_700_000_042))
    let tracker = model.scrollTracker(for: "s1")
    let (window, scrollView) = try mountStreamScrollWindow(model: model)
    defer { window.contentView = nil }

    try enterSuppressedOffBottomStateDuringBottomFollow(
      model: model, session: working, baseEntries: baseEntries, scrollView: scrollView,
      window: window)

    // 実位置は下端外かつ SwiftUI 前回値も false のため onScrollGeometryChange が再発火せず、
    // completeLayoutSettle(atBottom: false) のみがピン解除と離脱表示同期を担う。
    let groupId = try XCTUnwrap(model.displayedItems.workGroups.last?.id)
    model.toggleLogExpanded(groupId)
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return model.sessionStates["s1"]?.layoutSettleRequest == nil
      },
      timeout: Support.timeout, "展開精算の完了で layoutSettleRequest が消費される")
    XCTAssertFalse(tracker.isPinnedToBottom, "completeLayoutSettle(atBottom: false) でピンが解除される")
    XCTAssertEqual(tracker.isNearBottom, false, "completeLayoutSettle(atBottom: false) で下端外へ同期する")
    XCTAssertTrue(model.showsComposerLiveStatus, "completeLayoutSettle(atBottom: false) で離脱表示が立つ")
    model.handleBodyChange(.hubEvent(.entriesAppended(sessionId: "s1", entries: [])))
    XCTAssertNil(model.sessionStates["s1"]?.scrollRequest, "ピン解除後の追記で最下端へ引き戻さない")
  }
}
