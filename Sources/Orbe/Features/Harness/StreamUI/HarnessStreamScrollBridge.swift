import AppKit
import SwiftUI

/// 会話ストリームの縦スクロールの座標計算。矩形は `NSClipView.bounds` とその `contentInsets` で受ける。
enum HarnessStreamScrollMath {
  /// ページ移動で前のページと重ねて残す高さ。
  static let pageOverlap: CGFloat = 32

  /// 先頭・末尾を表示する `clipBounds.origin.y`。
  static func verticalBounds(
    documentBounds: NSRect, clipBounds: NSRect, contentInsets: NSEdgeInsets, isFlipped: Bool
  ) -> (topY: CGFloat, bottomY: CGFloat) {
    if isFlipped {
      let topY = documentBounds.minY - contentInsets.top
      return (topY, max(topY, documentBounds.maxY + contentInsets.bottom - clipBounds.height))
    }
    let bottomY = documentBounds.minY - contentInsets.bottom
    return (max(bottomY, documentBounds.maxY + contentInsets.top - clipBounds.height), bottomY)
  }

  static func pageTargetY(
    direction: HarnessTurnDirection, documentBounds: NSRect, clipBounds: NSRect,
    contentInsets: NSEdgeInsets, isFlipped: Bool
  ) -> CGFloat {
    let limits = verticalBounds(
      documentBounds: documentBounds, clipBounds: clipBounds, contentInsets: contentInsets,
      isFlipped: isFlipped)
    let visibleHeight = max(1, clipBounds.height - contentInsets.top - contentInsets.bottom)
    let step = max(1, visibleHeight - min(pageOverlap, visibleHeight * 0.2))
    let movesTowardLargerY = (direction == .next) == isFlipped
    let target = clipBounds.origin.y + (movesTowardLargerY ? step : -step)
    return min(max(target, min(limits.topY, limits.bottomY)), max(limits.topY, limits.bottomY))
  }

  static func isAtBottom(
    documentBounds: NSRect, clipBounds: NSRect, contentInsets: NSEdgeInsets, isFlipped: Bool,
    threshold: CGFloat = Theme.Layout.harnessScrollBottomPinThreshold
  ) -> Bool {
    let remaining =
      isFlipped
      ? documentBounds.maxY + contentInsets.bottom - clipBounds.maxY
      : clipBounds.minY + contentInsets.bottom - documentBounds.minY
    return remaining <= threshold
  }

  static func isAtBottom(_ geometry: ScrollGeometry) -> Bool {
    geometry.contentSize.height - geometry.visibleRect.maxY
      <= Theme.Layout.harnessScrollBottomPinThreshold
  }

  static func quantizedHeight(_ height: CGFloat) -> CGFloat {
    (height * 10).rounded() / 10
  }
}

/// ストリームの縦 `ScrollView` の実体（`NSScrollView`）を `latch` へ渡す不可視ビュー。
/// 最上段の余白に置き、内側にあるコードブロックや表の横スクロール領域を捕捉しないようにする。
struct HarnessStreamScrollViewBridge: NSViewRepresentable {
  let latch: BottomReachLatch

  func makeNSView(context: Context) -> ProbeView { ProbeView(latch: latch) }

  func updateNSView(_ view: ProbeView, context: Context) {}

  static func dismantleNSView(_ view: ProbeView, coordinator: ()) {
    view.detach()
  }

  final class ProbeView: NSView {
    private let latch: BottomReachLatch
    private weak var attachedScrollView: NSScrollView?

    init(latch: BottomReachLatch) {
      self.latch = latch
      super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToSuperview() {
      super.viewDidMoveToSuperview()
      resolveScrollView()
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      resolveScrollView()
    }

    func detach() {
      if let attachedScrollView { latch.detachScrollView(attachedScrollView) }
      attachedScrollView = nil
    }

    private func resolveScrollView() {
      let resolved = enclosingScrollView
      guard resolved !== attachedScrollView else { return }
      detach()
      attachedScrollView = resolved
      if let resolved { latch.attachScrollView(resolved) }
    }
  }
}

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

  var latest: Bool?
  var isUserScrolling = false
  var isSettlingBottomFollow = false
  var awaitsLiveInlineAppear = false
  var liveInlineHeight: CGFloat = 0
  var settleGeneration: UInt64 = 0
  var layoutSettleGeneration: UInt64 = 0
  private(set) var isDisposed = false

  private weak var scrollView: NSScrollView?
  private var keyboardSettleGeneration: UInt64 = 0
  private var convergenceGeneration: UInt64 = 0

  var isSuppressingUnpinReport: Bool {
    isSettlingBottomFollow || awaitsLiveInlineAppear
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
    cancelBottomConvergence()
  }

  func beginIntent(_ intent: ScrollIntent) {
    cancelKeyboardSettleWait()
    switch intent {
    case .userScrollStart, .keyboardPage, .jumpToTop, .jumpToTarget, .jumpToBottom(animated: true):
      cancelFollowWait()
      cancelLayoutSettleWait()
      cancelBottomConvergence()
    case .jumpToBottom(animated: false):
      cancelLayoutSettleWait()
      cancelBottomConvergence()
    case .layoutSettle(.expand):
      cancelFollowWait()
      cancelBottomConvergence()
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
    beginIntent(.keyboardPage)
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

  /// 先頭へ直接移動する。背後のスクロールビューを捕捉していなければ何もせず `false`。
  func scrollToTopDirectly() -> Bool {
    guard let scrollView, let document = scrollView.documentView else { return false }
    let clipView = scrollView.contentView
    scroll(
      scrollView,
      toY: HarnessStreamScrollMath.verticalBounds(
        documentBounds: document.bounds, clipBounds: clipView.bounds,
        contentInsets: clipView.contentInsets, isFlipped: document.isFlipped
      ).topY)
    latest = measureAtBottom()
    return true
  }

  /// 次のメインターンで実測し直して `onSettled` へ渡す。後続の操作・手動スクロールで取り消す。
  func scheduleKeyboardSettle(_ onSettled: @escaping @MainActor (Bool) -> Void) {
    keyboardSettleGeneration &+= 1
    let generation = keyboardSettleGeneration
    DispatchQueue.main.async { [self] in
      guard !isDisposed, keyboardSettleGeneration == generation, !isUserScrolling,
        let atBottom = measureAtBottom() ?? latest
      else { return }
      latest = atBottom
      onSettled(atBottom)
    }
  }

  /// 末尾への移動が推定高の誤差で下端手前に止まったとき、下端へ届くまで有限回だけ移動し直す。
  func scheduleBottomConvergence(
    proxy: ScrollViewProxy,
    remainingRetries: Int = 2,
    onComplete: @escaping @MainActor (Bool) -> Void
  ) {
    convergenceGeneration &+= 1
    let generation = convergenceGeneration
    DispatchQueue.main.async { [self] in
      guard !isDisposed, convergenceGeneration == generation, !isUserScrolling else { return }
      let atBottom = measureAtBottom() ?? latest ?? false
      if !atBottom, remainingRetries > 0 {
        proxy.scrollTo(HarnessSessionStreamView.bottomAnchorId, anchor: .bottom)
        scheduleBottomConvergence(
          proxy: proxy, remainingRetries: remainingRetries - 1, onComplete: onComplete)
        return
      }
      latest = atBottom
      onComplete(atBottom)
    }
  }

  func cancelFollowWait() {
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

  private func cancelBottomConvergence() {
    convergenceGeneration &+= 1
  }

  private func scroll(_ scrollView: NSScrollView, toY y: CGFloat) {
    let clipView = scrollView.contentView
    let target = NSRect(
      origin: NSPoint(x: clipView.bounds.origin.x, y: y), size: clipView.bounds.size)
    clipView.scroll(to: clipView.constrainBoundsRect(target).origin)
    scrollView.reflectScrolledClipView(clipView)
  }
}
