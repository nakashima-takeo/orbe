import SwiftUI

/// スクロール中の `@Observable` 再描画を避けるためのセッション別スクロール追跡器。
final class HarnessSessionScrollTracker {
  var visibleItemIDs: Set<String> = []
  var lastJumpedTurnIndex: Int?
  var isPinnedToBottom = true
}

/// セッション別のスクロール追跡・ターンジャンプ・スクロール要求。
extension HarnessStreamModel {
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

    tracker.lastJumpedTurnIndex = target.index
    tracker.isPinnedToBottom = false
    requestScroll(to: target.id, anchor: .top, animated: true, in: sid)
  }

  func updateItemVisibility(itemId: String, isVisible: Bool, in sessionId: String) {
    let tracker = scrollTracker(for: sessionId)
    if isVisible {
      tracker.visibleItemIDs.insert(itemId)
    } else {
      tracker.visibleItemIDs.remove(itemId)
    }
  }

  func markUserScrollStarted(in sessionId: String) {
    scrollTracker(for: sessionId).lastJumpedTurnIndex = nil
    sessionStates[sessionId]?.scrollRequest = nil
  }

  func updateBottomPin(_ pinned: Bool, in sessionId: String) {
    scrollTracker(for: sessionId).isPinnedToBottom = pinned
  }

  func consumeScrollRequest(serial: UInt64, in sessionId: String) {
    if sessionStates[sessionId]?.scrollRequest?.serial == serial {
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
    in sessionId: String
  ) {
    serialCounter &+= 1
    var state = sessionStates[sessionId] ?? HarnessSessionViewState()
    state.scrollRequest = HarnessScrollRequest(
      targetId: targetId, anchor: anchor, animated: animated, serial: serialCounter)
    sessionStates[sessionId] = state
  }
}
