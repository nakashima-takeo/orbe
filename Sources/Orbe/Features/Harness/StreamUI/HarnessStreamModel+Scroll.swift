import SwiftUI

/// スクロール中の `@Observable` 再描画を避けるためのセッション別スクロール追跡器。
final class HarnessSessionScrollTracker {
  var visibleItemIDs: Set<String> = []
  var lastJumpedTurnIndex: Int?
  /// 自動追従ポリシー（既定 `true`）。下端ピン中の追記・進行中回答伸長・ビューポート縮小で末尾へ追従する。
  var isPinnedToBottom = true
  /// 実測の下端到達状態。未計測は `nil`。
  var isNearBottom: Bool?
  /// 表示開始・セッション切替後の初回下端実測待ち。初回描画が下端外なら閲覧位置を保つためピンを解く。
  var awaitsInitialBottomMeasurement = true
  /// 表示中のストリームビューが所有するスクロール調停。
  weak var scrollLatch: BottomReachLatch?

  func resetForSessionSwitch() {
    lastJumpedTurnIndex = nil
    isNearBottom = nil
    awaitsInitialBottomMeasurement = true
  }

  func resetForStreamClear() {
    isPinnedToBottom = true
    lastJumpedTurnIndex = nil
    isNearBottom = nil
    awaitsInitialBottomMeasurement = true
  }
}

/// セッション別のスクロール追跡・ターンジャンプ・スクロール要求・発言ジャンプバーの現在ターン同期。
extension HarnessStreamModel {
  func isAwaitingExpandLayout(in sessionId: String) -> Bool {
    sessionStates[sessionId]?.layoutSettleRequest?.kind == .expand
  }

  /// 下端ピン有効・初回実測済み・非展開精算中で、非ユーザーの追記やビューポート縮小へ自動追従してよいか。
  func canAutoFollowBottom(in sessionId: String) -> Bool {
    guard screenMode.isStream else { return false }
    let tracker = scrollTracker(for: sessionId)
    return tracker.isPinnedToBottom
      && !tracker.awaitsInitialBottomMeasurement
      && !isAwaitingExpandLayout(in: sessionId)
  }

  func jumpTurn(_ direction: HarnessTurnDirection) {
    guard case .stream = screenMode else { return }
    let sid = activeDisplayedSessionId
    let tracker = scrollTracker(for: sid)
    let topVisible = displayedItems.first { tracker.visibleItemIDs.contains($0.id) }.map {
      HarnessTurnNavigator.VisibleItem(turnIndex: $0.turnIndex, isTurnAnchor: $0.isTurnAnchor)
    }
    guard
      let target = HarnessTurnNavigator.nextTarget(
        direction: direction,
        turnAnchorIDs: displayedTurnAnchorIDs,
        topVisibleItem: topVisible,
        lastJumpedIndex: tracker.lastJumpedTurnIndex
      )
    else { return }
    jumpToTurn(index: target.index)
  }

  /// 発言ジャンプバーのクリックと `⌥↑` / `⌥↓` が共有する単一のターンジャンプ。下端ピンを外して対象ターン先頭へ
  /// スクロールし、現在ターンを即時同期して発話カードを着地ハイライトする。
  func jumpToTurn(index: Int, highlight: Bool = true) {
    guard case .stream = screenMode, displayedTurnAnchorIDs.indices.contains(index) else { return }
    let sid = activeDisplayedSessionId
    let anchorId = displayedTurnAnchorIDs[index]
    let tracker = scrollTracker(for: sid)
    search.discardPendingStep()
    tracker.scrollLatch?.beginIntent(.jumpToTarget)
    tracker.lastJumpedTurnIndex = index
    tracker.isPinnedToBottom = false
    clearLayoutSettleRequest(in: sid)
    requestScroll(to: anchorId, anchor: .top, animated: true, origin: .userJump, in: sid)
    turnSpine.setActiveTurnIndex(index)
    if highlight {
      turnSpine.triggerLandingHighlight(anchorId: anchorId, isStaticPreview: previewNow != nil)
    }
  }

  /// 検索の一致が見える位置へ移動し、下端ピンを外す。一致を隠している折りたたみは開き、そのままにする。
  func jumpToSearchMatch(_ match: HarnessSearchMatch) {
    let sid = activeDisplayedSessionId
    prepareExplicitScrollNavigation(.jumpToTarget, in: sid)
    scrollTracker(for: sid).isPinnedToBottom = false
    for expansion in match.expansions where !isLogExpanded(expansion.id, in: sid) {
      sessionStates[sid, default: HarnessSessionViewState()].expandedOverrides[expansion.id] = true
    }
    requestScroll(
      to: match.fragment.itemId, anchor: .top, animated: false, origin: .searchMatch, in: sid)
    syncActiveTurnIndex()
  }

  /// 検索の一致への移動だけを止める。
  func cancelSearchMove() {
    let sid = activeDisplayedSessionId
    search.discardPendingStep()
    if sessionStates[sid]?.scrollRequest?.origin == .searchMatch {
      sessionStates[sid]?.scrollRequest = nil
    }
    scrollTracker(for: sid).scrollLatch?.cancelSearchMatchConvergence()
  }

  /// 会話の先頭へ移動し、下端ピンを外す。1 画面に収まる会話でも外す。
  func jumpToTop() {
    guard screenMode.isStream else { return }
    let sid = activeDisplayedSessionId
    prepareExplicitScrollNavigation(.jumpToTop, in: sid)
    scrollTracker(for: sid).isPinnedToBottom = false
    requestScroll(
      to: HarnessSessionStreamView.topAnchorId, anchor: .top, animated: false, origin: .userJump,
      in: sid)
    syncActiveTurnIndex()
  }

  /// 会話の末尾へ移動し、下端ピンを再有効化する。
  func jumpToBottom(animated: Bool = true) {
    guard screenMode.isStream else { return }
    let sid = activeDisplayedSessionId
    prepareExplicitScrollNavigation(.jumpToBottom(animated: animated), in: sid)
    scrollTracker(for: sid).isPinnedToBottom = true
    requestBottomScroll(animated: animated, origin: .userJump, in: sid)
  }

  /// 可視高より少し短い距離（前のページと少し重なる）を移動する。下端から離れたらピンを外し、`PageDown` による下端到達だけを、行の高さが確定した実測でピンへ反映する
  /// （推定高のままの一時的な下端到達で自動追従を始めないため）。
  func scrollPage(_ direction: HarnessTurnDirection) {
    guard screenMode.isStream else { return }
    let sid = activeDisplayedSessionId
    prepareExplicitScrollNavigation(.keyboardPage, in: sid)
    let tracker = scrollTracker(for: sid)
    tracker.scrollLatch?.performPageScroll(
      direction,
      onImmediate: { atBottom in
        if !atBottom { tracker.isPinnedToBottom = false }
        applyKeyboardScrollPosition(atBottom, in: sid)
      },
      onSettled: { [weak self] atBottom in
        if !atBottom {
          tracker.isPinnedToBottom = false
        } else if direction == .next {
          tracker.isPinnedToBottom = true
        }
        self?.applyKeyboardScrollPosition(atBottom, in: sid)
      })
  }

  func registerScrollLatch(_ latch: BottomReachLatch, for sessionId: String) {
    scrollTracker(for: sessionId).scrollLatch = latch
  }

  func unregisterScrollLatch(_ latch: BottomReachLatch, for sessionId: String) {
    let tracker = scrollTracker(for: sessionId)
    if tracker.scrollLatch === latch { tracker.scrollLatch = nil }
  }

  func disposeScrollLatches() {
    for tracker in scrollTrackers.values {
      tracker.scrollLatch?.dispose()
      tracker.scrollLatch = nil
    }
  }

  /// 送信・初回接続で会話の末尾へ移動する。
  func scrollToBottom(in sessionId: String) {
    search.discardPendingStep()
    let tracker = scrollTracker(for: sessionId)
    tracker.isPinnedToBottom = true
    tracker.awaitsInitialBottomMeasurement = false
    clearLayoutSettleRequest(in: sessionId)
    requestBottomScroll(animated: false, origin: .userJump, in: sessionId)
  }

  func autoScrollToBottomIfPinned(in sessionId: String) {
    guard canAutoFollowBottom(in: sessionId) else { return }
    requestBottomScroll(animated: false, origin: .autoFollow, in: sessionId)
  }

  func updateItemVisibility(itemId: String, isVisible: Bool, in sessionId: String) {
    let tracker = scrollTracker(for: sessionId)
    let changed =
      isVisible
      ? tracker.visibleItemIDs.insert(itemId).inserted
      : tracker.visibleItemIDs.remove(itemId) != nil
    if changed, sessionId == activeDisplayedSessionId {
      syncActiveTurnIndex()
    }
  }

  func markUserScrollStarted(in sessionId: String) {
    search.discardPendingStep()
    scrollTracker(for: sessionId).lastJumpedTurnIndex = nil
    sessionStates[sessionId]?.scrollRequest = nil
    clearLayoutSettleRequest(in: sessionId)
    if sessionId == activeDisplayedSessionId {
      syncActiveTurnIndex()
    }
  }

  func updateBottomPin(_ pinned: Bool, in sessionId: String) {
    let tracker = scrollTracker(for: sessionId)
    tracker.isPinnedToBottom = pinned
    if pinned {
      tracker.awaitsInitialBottomMeasurement = false
    }
    clearLayoutSettleRequest(in: sessionId)
  }

  func updateNearBottom(_ atBottom: Bool, in sessionId: String) {
    _ = applyNearBottom(atBottom, in: sessionId)
  }

  /// 明示的なログ・作業まとめの展開・折りたたみ直後のレイアウト確定処理。
  /// 展開で下端外へ出た場合はピンを解き、折りたたみで下端へ戻った場合は（ジャンプ直後でなければ）ピンへ復帰する。
  func completeLayoutSettle(serial: UInt64, atBottom: Bool?, in sessionId: String) {
    guard let request = sessionStates[sessionId]?.layoutSettleRequest,
      request.serial == serial
    else { return }
    sessionStates[sessionId]?.layoutSettleRequest = nil
    let tracker = scrollTracker(for: sessionId)
    switch request.kind {
    case .expand:
      if atBottom == false {
        let wasPinned = tracker.isPinnedToBottom
        tracker.isPinnedToBottom = false
        let synced = applyNearBottom(false, in: sessionId)
        if wasPinned, !synced, sessionId == activeDisplayedSessionId {
          syncActiveTurnIndex()
        }
      }
    case .collapse:
      if atBottom == true {
        let wasPinned = tracker.isPinnedToBottom
        if tracker.lastJumpedTurnIndex == nil {
          tracker.isPinnedToBottom = true
        }
        let synced = applyNearBottom(true, in: sessionId)
        if wasPinned != tracker.isPinnedToBottom, !synced, sessionId == activeDisplayedSessionId {
          syncActiveTurnIndex()
        }
      }
    }
  }

  /// 実測位置（ジャンプ直後・下端到達・最上可視アイテム）から現在ターンを解決して発言ジャンプバーへ渡す。
  func syncActiveTurnIndex() {
    let tracker = scrollTracker(for: activeDisplayedSessionId)
    let visible = tracker.visibleItemIDs
    let topVisibleTurnIndex =
      visible.isEmpty ? nil : (displayedItems.first { visible.contains($0.id) }?.turnIndex ?? 0)
    turnSpine.setActiveTurnIndex(
      HarnessTurnSpineBuilder.resolveActiveTurnIndex(
        turnCount: displayedTurnAnchorIDs.count,
        lastJumpedTurnIndex: tracker.lastJumpedTurnIndex,
        isNearBottom: tracker.isNearBottom,
        topVisibleTurnIndex: topVisibleTurnIndex,
        fallbackToBottom: isLive && tracker.isPinnedToBottom))
  }

  func consumeScrollRequest(serial: UInt64, in sessionId: String) {
    if sessionStates[sessionId]?.scrollRequest?.serial == serial {
      sessionStates[sessionId]?.scrollRequest = nil
    }
  }

  func clearLayoutSettleRequest(in sessionId: String) {
    if sessionStates[sessionId]?.layoutSettleRequest != nil {
      sessionStates[sessionId]?.layoutSettleRequest = nil
    }
  }

  func scrollTracker(for sessionId: String) -> HarnessSessionScrollTracker {
    if let existing = scrollTrackers[sessionId] { return existing }
    let created = HarnessSessionScrollTracker()
    scrollTrackers[sessionId] = created
    return created
  }

  func requestScroll(
    to targetId: String,
    anchor: UnitPoint,
    animated: Bool = false,
    origin: HarnessScrollRequest.Origin,
    in sessionId: String
  ) {
    serialCounter &+= 1
    var state = sessionStates[sessionId] ?? HarnessSessionViewState()
    state.scrollRequest = HarnessScrollRequest(
      targetId: targetId, anchor: anchor, animated: animated, origin: origin,
      serial: serialCounter)
    sessionStates[sessionId] = state
  }

  @discardableResult
  private func applyNearBottom(_ atBottom: Bool, in sessionId: String) -> Bool {
    let tracker = scrollTracker(for: sessionId)
    let pendingKind = sessionStates[sessionId]?.layoutSettleRequest?.kind
    let unpinForInitialOrExpansion =
      !atBottom && (tracker.awaitsInitialBottomMeasurement || pendingKind == .expand)
    let repinForCollapse =
      atBottom && pendingKind == .collapse && tracker.lastJumpedTurnIndex == nil
    tracker.awaitsInitialBottomMeasurement = false
    if (!atBottom && pendingKind == .expand) || (atBottom && pendingKind == .collapse) {
      sessionStates[sessionId]?.layoutSettleRequest = nil
    }
    var pinChanged = false
    if unpinForInitialOrExpansion, tracker.isPinnedToBottom {
      tracker.isPinnedToBottom = false
      pinChanged = true
    } else if repinForCollapse, !tracker.isPinnedToBottom {
      tracker.isPinnedToBottom = true
      pinChanged = true
    }
    guard tracker.isNearBottom != atBottom else {
      if pinChanged, sessionId == activeDisplayedSessionId {
        syncActiveTurnIndex()
        return true
      }
      return false
    }
    tracker.isNearBottom = atBottom
    if sessionId == activeDisplayedSessionId {
      syncActiveTurnIndex()
      syncComposerLiveStatus()
      return true
    }
    return false
  }

  /// キーボードと `↓ 最新へ` による移動の共通前処理。描画更新より先に走りうる先行の移動の収束・追従待機もここで取り消す。
  private func prepareExplicitScrollNavigation(
    _ intent: BottomReachLatch.ScrollIntent, in sessionId: String
  ) {
    composer.disarmInterrupt()
    search.discardPendingStep()
    boundBody?.hostView.clearHoveredLink()
    let tracker = scrollTracker(for: sessionId)
    tracker.scrollLatch?.beginIntent(intent)
    tracker.lastJumpedTurnIndex = nil
    tracker.awaitsInitialBottomMeasurement = false
    if sessionStates[sessionId]?.scrollRequest != nil {
      sessionStates[sessionId]?.scrollRequest = nil
    }
    clearLayoutSettleRequest(in: sessionId)
  }

  private func applyKeyboardScrollPosition(_ atBottom: Bool, in sessionId: String) {
    if !applyNearBottom(atBottom, in: sessionId), sessionId == activeDisplayedSessionId {
      syncActiveTurnIndex()
    }
  }

  /// 未消費の要求が利用者の明示操作による末尾移動なら、自動追従で置き換えてもその起点を引き継ぐ。
  private func requestBottomScroll(
    animated: Bool, origin: HarnessScrollRequest.Origin, in sessionId: String
  ) {
    let tracker = scrollTracker(for: sessionId)
    tracker.lastJumpedTurnIndex = nil
    if !animated, tracker.isNearBottom == false {
      tracker.isNearBottom = nil
    }
    let pending = sessionStates[sessionId]?.scrollRequest
    let supersedesUserJump =
      pending?.targetId == HarnessSessionStreamView.bottomAnchorId && pending?.origin == .userJump
    requestScroll(
      to: HarnessSessionStreamView.bottomAnchorId, anchor: .bottom, animated: animated,
      origin: supersedesUserJump ? .userJump : origin, in: sessionId)
    if sessionId == activeDisplayedSessionId {
      syncActiveTurnIndex()
      syncComposerLiveStatus()
    }
  }
}
