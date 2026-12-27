import AppKit
import SwiftUI

@MainActor
final class BottomReachLatch {
  enum ScrollIntent: Equatable {
    case userScrollStart
    case keyboardPage
    case jumpToTop
    case jumpToBottom(animated: Bool)
    case jumpToTarget
    case autoFollowBottom
    case layoutSettle(HarnessLayoutSettleRequest.Kind)
  }

  private enum ConvergenceGoal {
    case bottom
    case searchMatch
  }

  private struct Convergence {
    static let moveLimit = 12

    let goal: ConvergenceGoal
    var remainingMoves = Self.moveLimit
    var stableTurns = 0
    let canContinue: @MainActor () -> Bool
    let hasArrived: @MainActor (Bool) -> Bool
    let move: @MainActor () -> Bool
    let onSettled: @MainActor (Bool) -> Void
  }

  private static let convergenceStableTurns = 3

  var latest: Bool?
  var isUserScrolling = false
  var isSettlingBottomFollow = false
  var awaitsLiveInlineAppear = false
  var liveInlineHeight: CGFloat = 0
  var settleGeneration: UInt64 = 0
  var layoutSettleGeneration: UInt64 = 0
  private(set) var isDisposed = false
  private(set) var userScrollEndDeterminesPin = true

  private(set) weak var scrollView: NSScrollView?
  private var keyboardSettleGeneration: UInt64 = 0
  private var convergence: Convergence?
  private var moveGeneration: UInt64 = 0
  private var bottomMovesInTurn = 0

  var isConvergingToBottom: Bool { convergence?.goal == .bottom }

  var isSuppressingUnpinReport: Bool {
    isSettlingBottomFollow || awaitsLiveInlineAppear || isConvergingToBottom
  }

  func attachScrollView(_ scrollView: NSScrollView) {
    self.scrollView = scrollView
  }

  func detachScrollView(_ scrollView: NSScrollView) {
    if self.scrollView === scrollView { self.scrollView = nil }
  }

  func activate() {
    isDisposed = false
  }

  func dispose() {
    isDisposed = true
    isUserScrolling = false
    cancelFollowWait()
    cancelLayoutSettleWait()
    cancelKeyboardSettleWait()
    cancelPendingMove()
  }

  func beginIntent(_ intent: ScrollIntent) {
    cancelKeyboardSettleWait()
    switch intent {
    case .jumpToTop, .jumpToTarget:
      userScrollEndDeterminesPin = false
    case .userScrollStart, .keyboardPage, .jumpToBottom:
      userScrollEndDeterminesPin = true
    case .autoFollowBottom, .layoutSettle:
      break
    }
    switch intent {
    case .userScrollStart, .keyboardPage, .jumpToTop, .jumpToTarget, .jumpToBottom(animated: true):
      cancelFollowWait()
      cancelLayoutSettleWait()
      cancelPendingMove()
    case .jumpToBottom(animated: false):
      cancelLayoutSettleWait()
      cancelPendingMove()
    case .layoutSettle(.expand):
      cancelFollowWait()
      cancelPendingMove()
    case .autoFollowBottom, .layoutSettle(.collapse):
      break
    }
  }

  func measureAtBottom() -> Bool? {
    guard let scrollView, let document = scrollView.documentView else { return nil }
    let clipView = scrollView.contentView
    return HarnessStreamScrollMath.isAtBottom(
      documentBounds: document.bounds, clipBounds: clipView.bounds,
      contentInsets: clipView.contentInsets, isFlipped: document.isFlipped)
  }

  func performPageScroll(
    _ direction: HarnessTurnDirection,
    onImmediate: @MainActor (Bool) -> Void,
    onSettled: @escaping @MainActor (Bool) -> Void
  ) {
    guard let scrollView, let document = scrollView.documentView else { return }
    let clipView = scrollView.contentView
    scroll(
      scrollView,
      toY: HarnessStreamScrollMath.pageTargetY(
        direction: direction, documentBounds: document.bounds, clipBounds: clipView.bounds,
        contentInsets: clipView.contentInsets, isFlipped: document.isFlipped))
    let atBottom = measureAtBottom() ?? false
    latest = atBottom
    onImmediate(atBottom)
    scheduleKeyboardSettle(onSettled)
  }

  func scheduleKeyboardSettle(_ onSettled: @escaping @MainActor (Bool) -> Void) {
    keyboardSettleGeneration &+= 1
    let generation = keyboardSettleGeneration
    measureNextTurn { [self] in
      keyboardSettleGeneration == generation && !isUserScrolling
    } onMeasured: {
      onSettled($0)
    }
  }

  func convergeToBottom(
    canContinue: @escaping @MainActor () -> Bool = { true },
    move: @escaping @MainActor () -> Void,
    onSettled: @escaping @MainActor (Bool) -> Void
  ) {
    cancelPendingMove()
    convergence = Convergence(
      goal: .bottom, canContinue: canContinue, hasArrived: { $0 },
      move: {
        move()
        return false
      }, onSettled: onSettled)
    scheduleConvergenceCheck()
  }

  func convergeToSearchMatch(
    in search: HarnessStreamSearchModel,
    revealItem: @escaping @MainActor (String) -> Void,
    onSettled: @escaping @MainActor (Bool) -> Void
  ) {
    cancelPendingMove()
    var approach = HarnessSearchItemApproach()
    convergence = Convergence(
      goal: .searchMatch,
      canContinue: { true },
      hasArrived: { [self] _ in search.current == nil || showsCurrentMatch(of: search) },
      move: { [self] in
        if let location = currentMatchLocation(of: search) {
          reveal(location)
          return false
        }
        guard let itemID = search.current?.fragment.itemId else { return false }
        let distance = distanceFromShownItems(to: itemID, in: search.itemIDs)
        let (step, isCloser) = approach.next(distance: distance)
        switch step {
        case .jump: revealItem(itemID)
        case .neighbor(let direction): scrollToNeighbor(direction)
        case .backtrack(let pages): scrollBack(pages: pages)
        }
        return isCloser
      },
      onSettled: onSettled)
    scheduleConvergenceCheck()
  }

  func cancelSearchMatchConvergence() {
    guard convergence?.goal == .searchMatch else { return }
    cancelPendingMove()
  }

  func scrollToBottom(_ proxy: ScrollViewProxy) {
    proxy.scrollTo(HarnessSessionStreamView.bottomAnchorId, anchor: .bottom)
    bottomMovesInTurn += 1
    DispatchQueue.main.async { [self] in bottomMovesInTurn -= 1 }
  }

  func performAnimatedMove(_ move: @escaping @MainActor () -> Void) {
    guard bottomMovesInTurn > 0 else {
      move()
      return
    }
    let generation = moveGeneration
    DispatchQueue.main.async { [self] in
      guard moveGeneration == generation else { return }
      move()
    }
  }

  func layoutGeometryDidChange() {
    guard isConvergingToBottom else { return }
    convergence?.stableTurns = 0
  }

  private func scheduleConvergenceCheck() {
    let generation = moveGeneration
    measureNextTurn { [self] in
      moveGeneration == generation
    } onMeasured: { [self] in
      advanceConvergence(atBottom: $0)
    }
  }

  private func measureNextTurn(
    while isCurrent: @escaping @MainActor () -> Bool,
    onMeasured: @escaping @MainActor (Bool) -> Void
  ) {
    DispatchQueue.main.async { [self] in
      guard isCurrent() else { return }
      scrollView?.window?.contentView?.layoutSubtreeIfNeeded()
      guard isCurrent() else { return }
      let atBottom = measureAtBottom() ?? latest ?? false
      latest = atBottom
      onMeasured(atBottom)
    }
  }

  private func advanceConvergence(atBottom: Bool) {
    guard var current = convergence else { return }
    guard current.canContinue() else {
      cancelPendingMove()
      return
    }
    let hasArrived = current.hasArrived(atBottom)
    current.stableTurns = hasArrived ? current.stableTurns + 1 : 0
    guard current.stableTurns < Self.convergenceStableTurns,
      hasArrived || current.remainingMoves > 0
    else {
      cancelPendingMove()
      current.onSettled(atBottom)
      return
    }
    if !hasArrived {
      current.remainingMoves = current.move() ? Convergence.moveLimit : current.remainingMoves - 1
    }
    convergence = current
    scheduleConvergenceCheck()
  }

  private func cancelFollowWait() {
    isSettlingBottomFollow = false
    awaitsLiveInlineAppear = false
    settleGeneration &+= 1
  }

  private func cancelLayoutSettleWait() {
    layoutSettleGeneration &+= 1
  }

  private func cancelKeyboardSettleWait() {
    keyboardSettleGeneration &+= 1
  }

  private func cancelPendingMove() {
    convergence = nil
    moveGeneration &+= 1
  }

  func scroll(_ scrollView: NSScrollView, toY y: CGFloat) {
    scroll(scrollView, to: NSPoint(x: scrollView.contentView.bounds.origin.x, y: y))
  }

  func scroll(_ scrollView: NSScrollView, to origin: NSPoint) {
    let clipView = scrollView.contentView
    let target = NSRect(origin: origin, size: clipView.bounds.size)
    clipView.scroll(to: clipView.constrainBoundsRect(target).origin)
    scrollView.reflectScrolledClipView(clipView)
  }
}
