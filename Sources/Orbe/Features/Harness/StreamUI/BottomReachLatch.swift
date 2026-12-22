import AppKit
import SwiftUI

/// 会話ストリームの下端到達の最新実測値と、手動スクロール・下端追従・レイアウト確定・キーボード移動の調停
/// （描画更新を起こさない参照型）。
@MainActor
final class BottomReachLatch {
  /// スクロール位置を動かす操作。開始時に、両立しない待機中の処理を取り消す。
  enum ScrollIntent: Equatable {
    case userScrollStart
    case keyboardPage
    case jumpToTop
    case jumpToBottom(animated: Bool)
    case jumpToTarget
    case autoFollowBottom
    case layoutSettle(HarnessLayoutSettleRequest.Kind)
  }

  /// 末尾への明示移動の収束状態。
  private struct BottomConvergence {
    var remainingMoves = 12
    var stableTurns = 0
    let move: @MainActor () -> Void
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
  /// 手動スクロールの終わりの実測で下端ピンを決めてよいか。ピンを外すジャンプに割り込まれた手動スクロールは、
  /// 下端で終わってもピンを戻さない。
  private(set) var userScrollEndDeterminesPin = true

  private weak var scrollView: NSScrollView?
  private var keyboardSettleGeneration: UInt64 = 0
  private var convergence: BottomConvergence?
  private var moveGeneration: UInt64 = 0
  /// 現在のターンで発行した末尾への `scrollTo` の数。
  private var bottomMovesInTurn = 0

  var isConvergingToBottom: Bool { convergence != nil }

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

  /// 可視高より少し短い距離（前のページと少し重なる）を移動する。移動直後の実測を `onImmediate` へ、遅延生成された行の高さが確定した
  /// 次のメインターンの実測を `onSettled` へ渡す。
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

  /// 次のメインターンで実測し直して `onSettled` へ渡す。後続の操作・手動スクロールで取り消す。
  func scheduleKeyboardSettle(_ onSettled: @escaping @MainActor (Bool) -> Void) {
    keyboardSettleGeneration &+= 1
    let generation = keyboardSettleGeneration
    measureNextTurn { [self] in
      keyboardSettleGeneration == generation && !isUserScrolling
    } onMeasured: {
      onSettled($0)
    }
  }

  /// 末尾への明示移動を下端へ収束させる。遅延生成される行は表示されて初めて高さが確定し、着地した後に文書が伸びるため、
  /// 下端に着いた状態がレイアウト変化なしに数ターン続くまで `move` で移動し直す。`beginIntent` による後続の操作で取り消す。
  func convergeToBottom(
    move: @escaping @MainActor () -> Void,
    onSettled: @escaping @MainActor (Bool) -> Void
  ) {
    cancelPendingMove()
    convergence = BottomConvergence(move: move, onSettled: onSettled)
    scheduleConvergenceCheck()
  }

  func scrollToBottom(_ proxy: ScrollViewProxy) {
    proxy.scrollTo(HarnessSessionStreamView.bottomAnchorId, anchor: .bottom)
    bottomMovesInTurn += 1
    DispatchQueue.main.async { [self] in bottomMovesInTurn -= 1 }
  }

  /// アニメーション付きで移動する。末尾への `scrollTo` と同じターンに重ねると末尾へ寄せられるため、そのときだけ次の
  /// メインターンで始める。始める前なら `beginIntent` による後続の操作で取り消す。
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

  /// 文書の高さが変わったことを収束へ伝える。
  func contentHeightDidChange() {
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

  /// 次のメインターンで、未反映の描画更新とレイアウトを確定させてから下端到達を実測する。確定の最中に後続の操作がこの実測を
  /// 取り消すことがあるので、`isCurrent` は確定の前後で確かめる。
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
    current.stableTurns = atBottom ? current.stableTurns + 1 : 0
    guard current.stableTurns < Self.convergenceStableTurns, atBottom || current.remainingMoves > 0
    else {
      cancelPendingMove()
      current.onSettled(atBottom)
      return
    }
    if !atBottom { current.remainingMoves -= 1 }
    convergence = current
    if !atBottom { current.move() }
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

  private func scroll(_ scrollView: NSScrollView, toY y: CGFloat) {
    let clipView = scrollView.contentView
    let target = NSRect(
      origin: NSPoint(x: clipView.bounds.origin.x, y: y), size: clipView.bounds.size)
    clipView.scroll(to: clipView.constrainBoundsRect(target).origin)
    scrollView.reflectScrolledClipView(clipView)
  }
}
