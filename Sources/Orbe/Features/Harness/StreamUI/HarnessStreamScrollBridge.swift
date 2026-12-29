import AppKit
import SwiftUI

enum HarnessStreamScrollMath {
  static let pageOverlap: CGFloat = 32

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
    direction: HarnessTurnDirection, pages: Int = 1, passing shownRect: NSRect? = nil,
    documentBounds: NSRect, clipBounds: NSRect, contentInsets: NSEdgeInsets, isFlipped: Bool
  ) -> CGFloat {
    let limits = verticalBounds(
      documentBounds: documentBounds, clipBounds: clipBounds, contentInsets: contentInsets,
      isFlipped: isFlipped)
    let visibleHeight = max(1, clipBounds.height - contentInsets.top - contentInsets.bottom)
    let step = max(1, visibleHeight - min(pageOverlap, visibleHeight * 0.2))
    let movesTowardLargerY = (direction == .next) == isFlipped
    let distance = step * CGFloat(pages)
    var target = clipBounds.origin.y + (movesTowardLargerY ? distance : -distance)
    if let shownRect {
      let edge = movesTowardLargerY ? shownRect.maxY : shownRect.minY
      let centered = edge - clipBounds.height / 2
      target = movesTowardLargerY ? max(target, centered) : min(target, centered)
    }
    return min(max(target, min(limits.topY, limits.bottomY)), max(limits.topY, limits.bottomY))
  }

  static func searchTargetY(
    matchRect: NSRect, documentBounds: NSRect, clipBounds: NSRect, contentInsets: NSEdgeInsets,
    isFlipped: Bool
  ) -> CGFloat {
    let topInset = contentInsets.top + Theme.Layout.harnessSearchRevealTopInset
    let minY = clipBounds.minY + (isFlipped ? topInset : contentInsets.bottom)
    let maxY = clipBounds.maxY - (isFlipped ? contentInsets.bottom : topInset)
    guard matchRect.minY < minY || matchRect.maxY > maxY else { return clipBounds.minY }
    let limits = verticalBounds(
      documentBounds: documentBounds, clipBounds: clipBounds, contentInsets: contentInsets,
      isFlipped: isFlipped)
    let target = clipBounds.minY + matchRect.midY - (minY + maxY) / 2
    return min(max(target, min(limits.topY, limits.bottomY)), max(limits.topY, limits.bottomY))
  }

  static func searchTargetX(
    matchRect: NSRect, documentBounds: NSRect, clipBounds: NSRect
  ) -> CGFloat {
    guard matchRect.minX < clipBounds.minX || matchRect.maxX > clipBounds.maxX else {
      return clipBounds.minX
    }
    let target =
      matchRect.width > clipBounds.width
      ? matchRect.minX : matchRect.midX - clipBounds.width / 2
    let trailingX = max(documentBounds.minX, documentBounds.maxX - clipBounds.width)
    return min(max(target, documentBounds.minX), trailingX)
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

struct HarnessStreamScrollMetrics: Equatable {
  let atBottom: Bool
  let viewportHeight: CGFloat
  let contentHeight: CGFloat
  let textMetrics: HarnessTextMetrics

  init(_ geometry: ScrollGeometry, textMetrics: HarnessTextMetrics) {
    self.textMetrics = textMetrics
    atBottom = HarnessStreamScrollMath.isAtBottom(geometry)
    viewportHeight = HarnessStreamScrollMath.quantizedHeight(geometry.containerSize.height)
    contentHeight = HarnessStreamScrollMath.quantizedHeight(geometry.contentSize.height)
  }
}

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
