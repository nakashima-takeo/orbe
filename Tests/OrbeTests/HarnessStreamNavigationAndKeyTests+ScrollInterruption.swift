import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessStreamNavigationAndKeyTests {
  func testInteractingToAnimatingTurnJumpDoesNotRestoreBottomPin() throws {
    let sessions = [
      HarnessStreamSessionSummary(
        id: "s1", seq: 1, kind: .claude, parentId: nil, agent: nil, agentSource: nil,
        model: "claude-opus-4-6", state: .working)
    ]
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: sessions,
      entriesBySession: ["s1": makeScrollBoundaryEntries(messageCount: 12)])
    let tracker = model.scrollTracker(for: "s1")

    let (window, scrollView) = try mountStreamScrollWindow(model: model)
    defer { window.contentView = nil }

    model.updateBottomPin(true, in: "s1")
    requestAutoFollow(model)
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return model.sessionStates["s1"]?.scrollRequest == nil && self.isAtBottom(scrollView)
      },
      timeout: Support.timeout, "下端へピンする")
    XCTAssertTrue(tracker.isPinnedToBottom, "前提: 下端ピン有効状態から検証する")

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

  func testManualScrollInterruptedByJumpToTopDoesNotRestoreBottomPin() throws {
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: [liveScrollSummary(state: .working)],
      entriesBySession: ["s1": [.message(text: "短い回答")]],
      previewNow: Date(timeIntervalSince1970: 1_700_000_042))
    let tracker = model.scrollTracker(for: "s1")
    let (window, scrollView) = try mountStreamScrollWindow(model: model, height: 400)
    defer { window.contentView = nil }
    awaitKeyboardScroll(window, "前提: 下端内と実測される") { tracker.isNearBottom == true }
    func beginManualScroll() {
      sendTrackpadScroll(to: scrollView, dy: 1, phase: .began)
      awaitKeyboardScroll(window, "前提: 手動スクロール中になる") {
        tracker.scrollLatch?.isUserScrolling == true
      }
    }
    func endManualScroll() {
      sendTrackpadScroll(to: scrollView, dy: 0, phase: .ended)
      awaitKeyboardScroll(window, "手動スクロールが終わる") {
        tracker.scrollLatch?.isUserScrolling == false
      }
      settleKeyboardScroll(window)
    }

    beginManualScroll()
    XCTAssertTrue(model.handleFaceAction(.scrollToTop))
    endManualScroll()
    XCTAssertTrue(isAtBottom(scrollView), "前提: 下端内で終わる")
    XCTAssertFalse(tracker.isPinnedToBottom)

    beginManualScroll()
    endManualScroll()
    XCTAssertTrue(tracker.isPinnedToBottom)
  }

  func testUnpinClearsPendingAutoFollowOnlyAndGuardsMoveToBottomEntry() throws {
    try assertUnpinClearsPendingAutoFollowWithoutDroppingUserJump()
    try assertMoveToBottomAutoFollowRespectsCanAutoFollowBottom()
  }

  func testStreamResetModelWiringAbortsActiveConvergenceOnDraftReturnAndSessionSwitch() {
    let presentation = DesignSceneFixtures.harnessDraftPresentation(
      kind: .claude, available: Set(HarnessAgentKind.allCases))
    let s1 = liveScrollSummary(state: .working)
    let s2 = HarnessStreamSessionSummary(
      id: "s2", seq: 2, kind: .codex, parentId: "s1", agent: "worker", agentSource: .user,
      model: "gpt-5.4", state: .working)
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: [s1, s2],
      entriesBySession: ["s1": [.message(text: "親")], "s2": [.message(text: "子")]],
      previewNow: Date(timeIntervalSince1970: 1_700_000_042))

    let s1Probe = makeConvergenceProbe()
    let s2Probe = makeConvergenceProbe()
    model.registerScrollLatch(s1Probe.latch, for: "s1")
    model.registerScrollLatch(s2Probe.latch, for: "s2")
    nextTurn()
    assertConvergenceActive(s1Probe, label: "セッション切替元")
    assertConvergenceActive(s2Probe, label: "セッション切替先")
    model.inspectSession("s2")
    assertConvergenceAborted(s1Probe, label: "セッション切替元")
    assertConvergenceAborted(s2Probe, label: "セッション切替先")

    // inspectedSessionId == nil（親 s1 閲覧中）からドラフト復帰し、resetForStreamClear 経路を直接検証する
    model.inspectSession(nil)
    let draftProbe = makeConvergenceProbe()
    model.registerScrollLatch(draftProbe.latch, for: "s1")
    nextTurn()
    assertConvergenceActive(draftProbe, label: "ドラフト復帰")
    var backToDraft = HarnessStreamModel.PreviewSource(
      screenMode: .draft(banner: nil), cwd: "/Users/demo/orbe", sessions: [],
      entriesBySession: [:], pendingBySession: [:], activeGroupsByParent: [:], inquiries: [],
      waitsBySession: [:], previewNow: Date(timeIntervalSince1970: 1_700_000_042))
    backToDraft.draftPresentation = presentation
    model.previewSource = backToDraft
    model.reloadAll()
    assertConvergenceAborted(draftProbe, label: "ドラフト復帰")
  }

  private func assertUnpinClearsPendingAutoFollowWithoutDroppingUserJump() throws {
    let model = makeKeyboardScrollModel(turnCount: 2)
    let tracker = model.scrollTracker(for: "s1")
    model.updateBottomPin(true, in: "s1")
    model.autoScrollToBottomIfPinned(in: "s1")
    XCTAssertEqual(model.sessionStates["s1"]?.scrollRequest?.origin, .autoFollow)

    model.updateBottomPin(false, in: "s1")
    XCTAssertNil(model.sessionStates["s1"]?.scrollRequest, "ピン解除で未消費の自動追従要求をクリアする")

    model.jumpToBottom()
    XCTAssertEqual(model.sessionStates["s1"]?.scrollRequest?.origin, .userJump)
    model.updateBottomPin(false, in: "s1")
    XCTAssertEqual(
      model.sessionStates["s1"]?.scrollRequest?.origin, .userJump,
      "ピン解除で未消費のユーザー操作要求は消さない")

    for origin in [HarnessScrollRequest.Origin.autoFollow, .userJump] {
      let document = FlippedInterruptionDocumentView(
        frame: NSRect(x: 0, y: 0, width: 100, height: 400))
      let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 100, height: 400))
      scrollView.documentView = document
      let latch = BottomReachLatch()
      latch.attachScrollView(scrollView)
      model.registerScrollLatch(latch, for: "s1")
      model.updateBottomPin(true, in: "s1")

      XCTAssertTrue(model.handleLocalKeyDown(.specialKey(.pageUp)))
      XCTAssertTrue(tracker.isPinnedToBottom, "前提: 移動直後は下端内のためピンが残る")
      document.setFrameSize(NSSize(width: 100, height: 2_000))
      if origin == .autoFollow {
        model.autoScrollToBottomIfPinned(in: "s1")
      } else {
        model.requestScroll(
          to: HarnessSessionStreamView.bottomAnchorId, anchor: .bottom, animated: false,
          origin: .userJump, in: "s1")
      }
      nextTurn()

      XCTAssertFalse(tracker.isPinnedToBottom)
      if origin == .autoFollow {
        XCTAssertNil(
          model.sessionStates["s1"]?.scrollRequest,
          "scrollPage の onSettled(false) で未消費の自動追従要求をクリアする")
      } else {
        XCTAssertEqual(
          model.sessionStates["s1"]?.scrollRequest?.origin, .userJump,
          "scrollPage の onSettled(false) で未消費のユーザー操作要求は消さない")
      }
    }
  }

  private func assertMoveToBottomAutoFollowRespectsCanAutoFollowBottom() throws {
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: [liveScrollSummary(state: .working)],
      entriesBySession: ["s1": makeScrollBoundaryEntries(messageCount: 16)],
      previewNow: Date(timeIntervalSince1970: 1_700_000_042))
    let tracker = model.scrollTracker(for: "s1")
    let (window, scrollView) = try mountStreamScrollWindow(model: model)
    defer { window.contentView = nil }

    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return tracker.isNearBottom == false && !tracker.isPinnedToBottom
      },
      timeout: Support.timeout, "前提: 先頭付近でピン解除・非手動スクロール状態になる")
    let latch = try XCTUnwrap(tracker.scrollLatch)
    XCTAssertFalse(latch.isUserScrolling)
    XCTAssertFalse(model.canAutoFollowBottom(in: "s1"))

    requestAutoFollow(model)
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return model.sessionStates["s1"]?.scrollRequest == nil
      },
      timeout: Support.timeout, "未消費の自動追従要求が処理される")
    XCTAssertFalse(latch.isConvergingToBottom, "canAutoFollowBottom() == false で下端収束を始めない")
    settleKeyboardScroll(window)
    XCTAssertFalse(isAtBottom(scrollView), "自動追従の入口ガードにより閲覧位置を最下端へ引き戻さない")
    XCTAssertTrue(model.showsComposerLiveStatus)
  }

  private struct ActiveConvergenceProbe {
    let latch: BottomReachLatch
    let scrollView: NSScrollView
    let moves: () -> Int
    let settled: () -> [Bool]
  }

  private func makeConvergenceProbe() -> ActiveConvergenceProbe {
    let document = FlippedInterruptionDocumentView(
      frame: NSRect(x: 0, y: 0, width: 100, height: 1_000))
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
    return ActiveConvergenceProbe(
      latch: latch, scrollView: scrollView, moves: { moves }, settled: { settled })
  }

  private func assertConvergenceActive(
    _ probe: ActiveConvergenceProbe, label: String, file: StaticString = #filePath,
    line: UInt = #line
  ) {
    XCTAssertEqual(probe.moves(), 1, "\(label): 前提: 収束中で 1 回目の追従移動が走った", file: file, line: line)
    XCTAssertTrue(probe.latch.isConvergingToBottom, file: file, line: line)
    XCTAssertTrue(probe.latch.awaitsLiveInlineAppear, file: file, line: line)
  }

  private func assertConvergenceAborted(
    _ probe: ActiveConvergenceProbe, label: String, file: StaticString = #filePath,
    line: UInt = #line
  ) {
    XCTAssertFalse(
      probe.latch.isConvergingToBottom, "\(label): streamReset で収束を同期的に打ち切る", file: file,
      line: line)
    XCTAssertFalse(
      probe.latch.awaitsLiveInlineAppear, "\(label): streamReset で進行中表示の出現待ちを解除する",
      file: file, line: line)
    XCTAssertFalse(
      probe.latch.isSuppressingUnpinReport, "\(label): streamReset で離脱報告の抑止を解除する",
      file: file, line: line)
    nextTurn()
    XCTAssertEqual(probe.moves(), 1, "\(label): 打ち切り後は追加移動しない", file: file, line: line)
    XCTAssertEqual(probe.settled(), [], "\(label): 打ち切り時は onSettled を呼ばない", file: file, line: line)
  }
}

private final class FlippedInterruptionDocumentView: NSView {
  override var isFlipped: Bool { true }
}
