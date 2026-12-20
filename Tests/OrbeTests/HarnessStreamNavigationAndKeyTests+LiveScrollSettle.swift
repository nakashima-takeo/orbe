import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// 初回実測待ちガード・消費型レイアウト精算（展開 `onDisappear`/マウント前/未消費 `scrollRequest` クリア・
/// 折りたたみ下端復帰とジャンプ直後／下端外維持）を守る。
extension HarnessStreamNavigationAndKeyTests {
  /// 初回下端実測待ち（`awaitsInitialBottomMeasurement == true`）の間は、追記や進行中更新が届いても
  /// 自動追従要求を発行せず、実ビューの初回描画が下端外なら閲覧位置を保つことを守る。
  func testInitialBottomMeasurementGuardBlocksAutoScrollUntilMeasured() throws {
    let working = liveScrollSummary(state: .working)
    let entries = makeScrollBoundaryEntries(messageCount: 16)
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: [working],
      entriesBySession: ["s1": entries],
      previewNow: Date(timeIntervalSince1970: 1_700_000_042))
    let tracker = model.scrollTracker(for: "s1")
    XCTAssertTrue(tracker.awaitsInitialBottomMeasurement, "前提: 初回実測待ち")

    model.handleBodyChange(.hubEvent(.entriesAppended(sessionId: "s1", entries: [])))
    XCTAssertNil(model.sessionStates["s1"]?.scrollRequest, "初回実測待ち中の追記では自動追従しない")

    model.previewSource = HarnessStreamModel.PreviewSource(
      screenMode: .stream(banner: nil), cwd: "/Users/demo/orbe", sessions: [working],
      entriesBySession: ["s1": entries], pendingBySession: ["s1": [.message(text: "伸長")]],
      activeGroupsByParent: [:], inquiries: [], waitsBySession: [:],
      previewNow: Date(timeIntervalSince1970: 1_700_000_042))
    model.handleBodyChange(.hubEvent(.pendingChanged(sessionId: "s1")))
    XCTAssertNil(model.sessionStates["s1"]?.scrollRequest, "初回実測待ち中の進行中伸長では自動追従しない")

    let (window, scrollView) = try mountStreamScrollWindow(model: model)
    defer { window.contentView = nil }
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return tracker.isNearBottom == false
      },
      timeout: Support.timeout, "初回マウントで下端外として実測される")
    XCTAssertFalse(isAtBottom(scrollView), "初回実測前の追記で最下端へ強制ジャンプしない")
    XCTAssertFalse(tracker.isPinnedToBottom)
    XCTAssertTrue(model.showsComposerLiveStatus)
  }

  /// 展開開始時に未消費 `scrollRequest` をクリアすること、展開直後の `onDisappear`→`onAppear` や
  /// マウント前展開でも消費型レイアウト精算が確実に回収され自動追従が止まらないことを守る。
  func testExpansionClearsPendingScrollRequestAndSurvivesDisappearAndPreMountExpand() throws {
    try assertExpandClearsPendingScrollRequest()
    try assertExpandLayoutSettlesAfterDisappearAndReappear()
    try assertPreMountExpandAllSettlesOnInitialMount()
  }

  /// ログ／作業まとめの展開で下端ピンが外れた後に折りたたんで下端へ戻った場合（個別・`⌃O` 一括・
  /// 既に下端到達済みのピン解除状態からの折りたたみとも）下端ピンへ自動復帰し、
  /// ターンジャンプ直後・折りたたみ後も下端外のまま・古い精算通知では誤復帰・誤消費しないことを守る。
  func testCollapseReturningToBottomRestoresAutoFollowAndRespectsJumpCursorAndOffBottom() throws {
    try assertSingleCollapseToShortStreamRestoresBottomPin()
    try assertExpandAndCollapseAllRestoresBottomPin()
    try assertCollapseWhileAlreadyAtBottomRestoresPinAndIgnoresStaleSerial()
    try assertCollapseDoesNotRestorePinAfterTurnJumpOrWhileStillOffBottom()
  }

  private func assertExpandClearsPendingScrollRequest() throws {
    let working = liveScrollSummary(state: .working)
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: [working],
      entriesBySession: [
        "s1": [
          .tool(
            HarnessToolEntry(
              id: "t-clear", title: "clear.log", kind: "execute", status: .completed, content: [],
              output: "line"))
        ]
      ])
    model.updateNearBottom(true, in: "s1")
    model.handleBodyChange(.hubEvent(.entriesAppended(sessionId: "s1", entries: [])))
    XCTAssertNotNil(model.sessionStates["s1"]?.scrollRequest, "前提: 先行の追従要求が積まれている")

    let groupId = try XCTUnwrap(model.displayedItems.workGroups.first?.id)
    model.toggleLogExpanded(groupId)
    XCTAssertNil(model.sessionStates["s1"]?.scrollRequest, "個別展開開始で未消費 scrollRequest をクリアする")
    XCTAssertEqual(model.sessionStates["s1"]?.layoutSettleRequest?.kind, .expand)

    // 折りたたみ → 再度追記を積んでから一括展開でも未消費 scrollRequest をクリアする。
    model.toggleLogExpanded(groupId)
    model.updateBottomPin(true, in: "s1")
    model.handleBodyChange(.hubEvent(.entriesAppended(sessionId: "s1", entries: [])))
    XCTAssertNotNil(model.sessionStates["s1"]?.scrollRequest)

    model.toggleExpandAllLogs()
    XCTAssertNil(model.sessionStates["s1"]?.scrollRequest, "一括展開開始で未消費 scrollRequest をクリアする")
    XCTAssertEqual(model.sessionStates["s1"]?.layoutSettleRequest?.kind, .expand)
  }

  private func assertExpandLayoutSettlesAfterDisappearAndReappear() throws {
    let working = liveScrollSummary(state: .working)
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: [working],
      entriesBySession: [
        "s1": [
          .tool(
            HarnessToolEntry(
              id: "t-reappear", title: "short", kind: "execute", status: .completed, content: [],
              output: "one"))
        ]
      ],
      previewNow: Date(timeIntervalSince1970: 1_700_000_042))
    let container = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 140))
    let window = OffscreenOrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 420, height: 140),
      styleMask: [.borderless], backing: .buffered, defer: false)
    let hosting = NSHostingView(
      rootView: ObservedSessionStreamHost(model: model)
        .frame(width: 420, height: 140)
        .environment(\.localization, LocalizationStore(language: .ja))
        .environment(\.chromeFontResolver, ChromeFontResolver()))
    hosting.frame = container.bounds
    container.addSubview(hosting)
    window.contentView = container
    defer { window.contentView = nil }
    placeOffscreen(window)
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return model.scrollTracker(for: "s1").isNearBottom == true
      },
      timeout: Support.timeout, "短いストリームが下端内として計測される")

    // 展開直後（onChange 評価済み・次ランループ到達前）に removeFromSuperview() で onDisappear を起こす。
    let groupId = try XCTUnwrap(model.displayedItems.workGroups.first?.id)
    model.toggleLogExpanded(groupId)
    XCTAssertEqual(model.sessionStates["s1"]?.layoutSettleRequest?.kind, .expand)
    window.contentView?.layoutSubtreeIfNeeded()
    hosting.removeFromSuperview()
    flush(window)
    nextTurn()
    XCTAssertNotNil(
      model.sessionStates["s1"]?.layoutSettleRequest,
      "onDisappear で旧クロージャが無効化され、未精算要求がそのまま保持される")

    // 再出現（addSubview → onAppear）で未精算分が安全に精算・消費され、自動追従が回復する。
    container.addSubview(hosting)
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return model.sessionStates["s1"]?.layoutSettleRequest == nil
      },
      timeout: Support.timeout, "再出現時の onAppear で未精算の展開要求が精算・消費される")
    XCTAssertTrue(model.scrollTracker(for: "s1").isPinnedToBottom, "下端内に収まるためピンを維持する")
    model.handleBodyChange(.hubEvent(.entriesAppended(sessionId: "s1", entries: [])))
    XCTAssertEqual(
      model.sessionStates["s1"]?.scrollRequest?.targetId, HarnessSessionStreamView.bottomAnchorId,
      "再出現精算後に追記の自動追従が止まらない")
  }

  private func assertPreMountExpandAllSettlesOnInitialMount() throws {
    let working = liveScrollSummary(state: .working)
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: [working],
      entriesBySession: [
        "s1": [
          .tool(
            HarnessToolEntry(
              id: "t-premount", title: "short", kind: "execute", status: .completed, content: [],
              output: "one"))
        ]
      ],
      expandAllLogs: true,
      previewNow: Date(timeIntervalSince1970: 1_700_000_042))
    XCTAssertEqual(model.sessionStates["s1"]?.layoutSettleRequest?.kind, .expand)

    let (window, _) = try mountStreamScrollWindow(model: model)
    defer { window.contentView = nil }
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return model.sessionStates["s1"]?.layoutSettleRequest == nil
          && model.scrollTracker(for: "s1").isNearBottom == true
      },
      timeout: Support.timeout, "マウント前展開の未精算要求が初回マウント時に消費される")
    XCTAssertTrue(model.scrollTracker(for: "s1").isPinnedToBottom)
    model.handleBodyChange(.hubEvent(.entriesAppended(sessionId: "s1", entries: [])))
    XCTAssertEqual(
      model.sessionStates["s1"]?.scrollRequest?.targetId, HarnessSessionStreamView.bottomAnchorId,
      "マウント前展開の精算後に自動追従が機能する")
  }

  private func assertSingleCollapseToShortStreamRestoresBottomPin() throws {
    let working = liveScrollSummary(state: .working)
    let longOutput = (0..<24).map { "collapse-line-\($0)" }.joined(separator: "\n")
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: [working],
      entriesBySession: [
        "s1": [
          .tool(
            HarnessToolEntry(
              id: "t-collapse", title: "long.log", kind: "execute", status: .completed, content: [],
              output: longOutput))
        ]
      ],
      previewNow: Date(timeIntervalSince1970: 1_700_000_042))
    let (window, scrollView) = try mountStreamScrollWindow(model: model)
    defer { window.contentView = nil }
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return model.scrollTracker(for: "s1").isNearBottom == true
      },
      timeout: Support.timeout, "折りたたみ初期状態は 1 画面未満で下端ピン成立")

    let groupId = try XCTUnwrap(model.displayedItems.workGroups.first?.id)
    model.toggleLogExpanded(groupId)
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return !self.isAtBottom(scrollView) && !model.scrollTracker(for: "s1").isPinnedToBottom
          && model.showsComposerLiveStatus
      },
      timeout: Support.timeout, "展開で 1 画面超になりピン解除と ↓ 最新へ 表示へ移る")

    // そのまま折りたたむと 1 画面未満へ戻り、↓ 最新へ が消えると同時に下端ピンへ自動復帰する。
    model.toggleLogExpanded(groupId)
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return self.isAtBottom(scrollView)
          && !model.showsComposerLiveStatus
          && model.scrollTracker(for: "s1").isPinnedToBottom
          && model.sessionStates["s1"]?.layoutSettleRequest == nil
      },
      timeout: Support.timeout, "折りたたみで下端へ戻ると下端ピンへ自動復帰する")

    model.handleBodyChange(.hubEvent(.entriesAppended(sessionId: "s1", entries: [])))
    XCTAssertEqual(
      model.sessionStates["s1"]?.scrollRequest?.targetId, HarnessSessionStreamView.bottomAnchorId,
      "折りたたみ復帰後の追記で自動追従する")
  }

  private func assertExpandAndCollapseAllRestoresBottomPin() throws {
    let working = liveScrollSummary(state: .working)
    let longOutput = (0..<24).map { "all-collapse-\($0)" }.joined(separator: "\n")
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: [working],
      entriesBySession: [
        "s1": [
          .tool(
            HarnessToolEntry(
              id: "t-all-collapse", title: "all.log", kind: "execute", status: .completed,
              content: [], output: longOutput))
        ]
      ],
      previewNow: Date(timeIntervalSince1970: 1_700_000_042))
    let (window, scrollView) = try mountStreamScrollWindow(model: model)
    defer { window.contentView = nil }
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return model.scrollTracker(for: "s1").isNearBottom == true
      },
      timeout: Support.timeout, "初期状態で下端内")

    model.toggleExpandAllLogs()
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return !self.isAtBottom(scrollView) && !model.scrollTracker(for: "s1").isPinnedToBottom
      },
      timeout: Support.timeout, "⌃O 全展開で下端外となりピン解除")

    model.toggleExpandAllLogs()
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return self.isAtBottom(scrollView)
          && model.scrollTracker(for: "s1").isPinnedToBottom
          && model.sessionStates["s1"]?.layoutSettleRequest == nil
      },
      timeout: Support.timeout, "⌃O 全折りたたみで下端へ戻ると下端ピンへ復帰する")
  }

  private func assertCollapseDoesNotRestorePinAfterTurnJumpOrWhileStillOffBottom() throws {
    let working = liveScrollSummary(state: .working)
    let entries: [HarnessEntry] = [
      .delivered(items: [HarnessDeliveredItem(kind: .human, summary: "t0", shown: "質問0")]),
      .tool(
        HarnessToolEntry(
          id: "t-jump", title: "ok", kind: "execute", status: .completed, content: [], output: "x")),
      .delivered(items: [HarnessDeliveredItem(kind: .human, summary: "t1", shown: "質問1")]),
      .message(text: "回答1"),
    ]
    let jumpModel = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: [working],
      entriesBySession: ["s1": entries],
      previewNow: Date(timeIntervalSince1970: 1_700_000_042))
    let groupId = try XCTUnwrap(jumpModel.displayedItems.workGroups.first?.id)
    jumpModel.toggleLogExpanded(groupId)
    jumpModel.updateNearBottom(true, in: "s1")
    jumpModel.jumpToTurn(index: 0)
    XCTAssertFalse(jumpModel.scrollTracker(for: "s1").isPinnedToBottom)
    XCTAssertEqual(jumpModel.scrollTracker(for: "s1").lastJumpedTurnIndex, 0)

    jumpModel.toggleLogExpanded(groupId)
    let collapseSerial = try XCTUnwrap(jumpModel.sessionStates["s1"]?.layoutSettleRequest?.serial)
    jumpModel.completeLayoutSettle(serial: collapseSerial, atBottom: true, in: "s1")
    XCTAssertFalse(
      jumpModel.scrollTracker(for: "s1").isPinnedToBottom,
      "ターンジャンプ直後（lastJumpedTurnIndex != nil）の折りたたみではピンへ誤復帰しない")

    // 対照 2: 折りたたみ後も下端外（atBottom == false）ならピンは解除のまま。
    jumpModel.markUserScrollStarted(in: "s1")
    jumpModel.updateBottomPin(false, in: "s1")
    jumpModel.toggleLogExpanded(groupId)
    jumpModel.toggleLogExpanded(groupId)
    let offBottomSerial = try XCTUnwrap(jumpModel.sessionStates["s1"]?.layoutSettleRequest?.serial)
    jumpModel.completeLayoutSettle(serial: offBottomSerial, atBottom: false, in: "s1")
    XCTAssertFalse(jumpModel.scrollTracker(for: "s1").isPinnedToBottom, "折りたたみ後も下端外ならピン解除を維持")
  }

  private func assertCollapseWhileAlreadyAtBottomRestoresPinAndIgnoresStaleSerial() throws {
    let tool = HarnessToolEntry(
      id: "t-repin", title: "repin.log", kind: "execute", status: .completed, content: [],
      output: (0..<24).map { "repin-line-\($0)" }.joined(separator: "\n"))
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: [liveScrollSummary(state: .working)],
      entriesBySession: ["s1": [.tool(tool)]],
      previewNow: Date(timeIntervalSince1970: 1_700_000_042))
    let window = OffscreenOrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 420, height: 140),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = NSHostingView(
      rootView: ObservedSessionStreamHost(model: model)
        .environment(\.localization, LocalizationStore(language: .ja))
        .environment(\.chromeFontResolver, ChromeFontResolver()))
    defer { window.contentView = nil }
    placeOffscreen(window)
    let tracker = model.scrollTracker(for: "s1")
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return tracker.isNearBottom == true
      },
      timeout: Support.timeout, "初期状態で下端内として計測される")

    // 展開で下端外→ピン解除した後、ウィンドウ縦拡大で既に下端内（isNearBottom == true）だがピン解除のままにする。
    let groupId = try XCTUnwrap(model.displayedItems.workGroups.first?.id)
    model.toggleLogExpanded(groupId)
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return !tracker.isPinnedToBottom && tracker.isNearBottom == false
      },
      timeout: Support.timeout, "展開で下端外となりピン解除される")
    window.setContentSize(NSSize(width: 420, height: 700))
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return tracker.isNearBottom == true
      },
      timeout: Support.timeout, "ウィンドウ縦拡大で下端内へ戻るがピンは解除のまま")
    XCTAssertFalse(tracker.isPinnedToBottom, "非ユーザー拡大のみではピンは解除のまま")

    // 既に atBottom == true のまま折りたたむと onScrollGeometryChange が再発火せず、
    // completeLayoutSettle(atBottom: true) のみがピン復帰を担う。
    model.toggleLogExpanded(groupId)
    let collapseSerial = try XCTUnwrap(model.sessionStates["s1"]?.layoutSettleRequest?.serial)
    model.completeLayoutSettle(serial: collapseSerial - 1, atBottom: false, in: "s1")
    XCTAssertEqual(
      model.sessionStates["s1"]?.layoutSettleRequest?.serial, collapseSerial,
      "古い serial の精算通知では最新の layoutSettleRequest を消費しない")
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return model.sessionStates["s1"]?.layoutSettleRequest == nil
      },
      timeout: Support.timeout, "completeLayoutSettle(atBottom: true) で精算が完了する")
    XCTAssertTrue(tracker.isPinnedToBottom, "既に下端内のピン解除状態から折りたたむと下端ピンへ復帰する")
    model.handleBodyChange(.hubEvent(.entriesAppended(sessionId: "s1", entries: [])))
    XCTAssertEqual(
      model.sessionStates["s1"]?.scrollRequest?.targetId, HarnessSessionStreamView.bottomAnchorId,
      "ピン復帰後の追記で自動追従が再開する")
  }
}
