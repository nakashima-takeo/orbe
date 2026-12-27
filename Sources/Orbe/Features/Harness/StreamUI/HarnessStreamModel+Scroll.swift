import SwiftUI

@MainActor
final class HarnessSessionScrollTracker {
  var visibleItemIDs: Set<String> = []
  var lastJumpedTurnIndex: Int?
  var isPinnedToBottom = true
  var isNearBottom: Bool?
  var awaitsInitialBottomMeasurement = true
  weak var scrollLatch: BottomReachLatch?

  func resetForSessionSwitch() {
    scrollLatch?.beginIntent(.streamReset)
    lastJumpedTurnIndex = nil
    isNearBottom = nil
    awaitsInitialBottomMeasurement = true
  }

  func resetForStreamClear() {
    scrollLatch?.beginIntent(.streamReset)
    isPinnedToBottom = true
    lastJumpedTurnIndex = nil
    isNearBottom = nil
    awaitsInitialBottomMeasurement = true
  }
}

extension HarnessStreamModel {
  func isAwaitingExpandLayout(in sessionId: String) -> Bool {
    sessionStates[sessionId]?.layoutSettleRequest?.kind == .expand
  }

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

  func cancelSearchMove() {
    let sid = activeDisplayedSessionId
    search.discardPendingStep()
    if sessionStates[sid]?.scrollRequest?.origin == .searchMatch {
      sessionStates[sid]?.scrollRequest = nil
    }
    scrollTracker(for: sid).scrollLatch?.cancelSearchMatchConvergence()
  }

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

  func jumpToBottom(animated: Bool = true) {
    guard screenMode.isStream else { return }
    let sid = activeDisplayedSessionId
    prepareExplicitScrollNavigation(.jumpToBottom(animated: animated), in: sid)
    scrollTracker(for: sid).isPinnedToBottom = true
    requestBottomScroll(animated: animated, origin: .userJump, in: sid)
  }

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
          self?.clearPendingAutoFollowRequest(in: sid)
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
    } else {
      clearPendingAutoFollowRequest(in: sessionId)
    }
    clearLayoutSettleRequest(in: sessionId)
  }

  func updateNearBottom(_ atBottom: Bool, in sessionId: String) {
    _ = applyNearBottom(atBottom, in: sessionId)
  }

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

  private func clearPendingAutoFollowRequest(in sessionId: String) {
    if sessionStates[sessionId]?.scrollRequest?.origin == .autoFollow {
      sessionStates[sessionId]?.scrollRequest = nil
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
