import SwiftUI

/// スクロール中の `@Observable` 再描画を避けるためのセッション別スクロール追跡器。
final class HarnessSessionScrollTracker {
  var visibleItemIDs: Set<String> = []
  var lastJumpedTurnIndex: Int?
  /// 自動追従ポリシー（既定 `true`）。下端ピン中の追記・進行中回答伸長で末尾へ追従する。
  var isPinnedToBottom = true
  /// 実測の下端到達状態。未計測は `nil`。
  var isNearBottom: Bool?
  /// 表示開始・セッション切替後の初回下端実測待ち。初回描画が下端外なら閲覧位置を保つためピンを解く。
  var awaitsInitialBottomMeasurement = true
  /// 明示的なログ・作業まとめ展開の直後レイアウト待ち。展開により下端外へ出た場合のみピンを解く。
  var pendingExpansionUnpin = false
}

/// セッション別のスクロール追跡・ターンジャンプ・スクロール要求・発言ジャンプバーの現在ターン同期。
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
    jumpToTurn(index: target.index)
  }

  /// 発言ジャンプバーのクリックと `⌥↑` / `⌥↓` が共有する単一のターンジャンプ。下端ピンを外して対象ターン先頭へ
  /// スクロールし、現在ターンを即時同期して発話カードを着地ハイライトする。
  func jumpToTurn(index: Int, highlight: Bool = true) {
    guard case .stream = screenMode, displayedTurnAnchorIDs.indices.contains(index) else { return }
    let sid = activeDisplayedSessionId
    let anchorId = displayedTurnAnchorIDs[index]
    let tracker = scrollTracker(for: sid)
    tracker.lastJumpedTurnIndex = index
    tracker.isPinnedToBottom = false
    requestScroll(to: anchorId, anchor: .top, animated: true, in: sid)
    turnSpine.setActiveTurnIndex(index)
    if highlight {
      turnSpine.triggerLandingHighlight(anchorId: anchorId, isStaticPreview: previewNow != nil)
    }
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
    scrollTracker(for: sessionId).lastJumpedTurnIndex = nil
    sessionStates[sessionId]?.scrollRequest = nil
    if sessionId == activeDisplayedSessionId {
      syncActiveTurnIndex()
    }
  }

  func updateBottomPin(_ pinned: Bool, in sessionId: String) {
    let tracker = scrollTracker(for: sessionId)
    tracker.isPinnedToBottom = pinned
    if pinned {
      tracker.awaitsInitialBottomMeasurement = false
      tracker.pendingExpansionUnpin = false
    }
  }

  func updateNearBottom(_ atBottom: Bool, in sessionId: String) {
    let tracker = scrollTracker(for: sessionId)
    let unpinForInitialOrExpansion =
      !atBottom && (tracker.awaitsInitialBottomMeasurement || tracker.pendingExpansionUnpin)
    tracker.awaitsInitialBottomMeasurement = false
    if !atBottom {
      tracker.pendingExpansionUnpin = false
    }
    if unpinForInitialOrExpansion {
      tracker.isPinnedToBottom = false
    }
    guard tracker.isNearBottom != atBottom else {
      if unpinForInitialOrExpansion, sessionId == activeDisplayedSessionId {
        syncActiveTurnIndex()
      }
      return
    }
    tracker.isNearBottom = atBottom
    if sessionId == activeDisplayedSessionId {
      syncActiveTurnIndex()
      syncComposerLiveStatus()
    }
  }

  /// 明示的なログ・作業まとめ展開の直後レイアウト完了時の確定処理。下端外ならピンを解き、下端内なら維持する。
  func completeExpansionLayout(atBottom: Bool?, in sessionId: String) {
    let tracker = scrollTracker(for: sessionId)
    guard tracker.pendingExpansionUnpin else { return }
    tracker.pendingExpansionUnpin = false
    if atBottom == false {
      tracker.isPinnedToBottom = false
      updateNearBottom(false, in: sessionId)
      if sessionId == activeDisplayedSessionId {
        syncActiveTurnIndex()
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
