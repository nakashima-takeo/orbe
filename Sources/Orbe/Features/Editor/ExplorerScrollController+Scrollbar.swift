import AppKit

extension ExplorerScrollController {
  func installScrollbar(in scrollView: NSScrollView) {
    let tracker = ExplorerScrollHoverTracker()
    tracker.controller = self
    let area = NSTrackingArea(
      rect: .zero,
      options: [
        .mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect,
        .enabledDuringMouseDrag,
      ],
      owner: tracker)
    hoverTracker = tracker
    hoverArea = area
    scrollView.addTrackingArea(area)
    ensureScrollbarOnTop(in: scrollView)
    reflectScrollbar(notesChange: false)
  }

  func teardownScrollbar() {
    Self.removeScrollbar(scrollbar, from: scrollView, area: hoverArea)
    hoverArea = nil
    hoverTracker = nil
    lastRawPosition = nil
    hasDeferredUserScrollChange = false
  }

  static func removeScrollbar(
    _ scrollbar: SidebarScrollbar, from scrollView: NSScrollView?, area: NSTrackingArea?
  ) {
    if let area { scrollView?.removeTrackingArea(area) }
    scrollbar.removeFromSuperview()
    scrollbar.reset()
  }

  func reflectScrollbar(notesChange: Bool) {
    guard let scrollView, let document = scrollView.documentView else { return }
    let bounds = scrollView.contentView.bounds
    let total = document.frame.height
    guard bounds.height > 0, total > 0 else { return }
    lastRawPosition = bounds.minY
    let metrics = SidebarScrollbar.Metrics(
      position: bounds.minY, total: total, visible: bounds.height)
    ensureScrollbarOnTop(in: scrollView)
    scrollbar.reflect(metrics, notesChange: notesChange)
  }

  func ensureScrollbarOnTop(in scrollView: NSScrollView) {
    guard scrollbar.superview === scrollView else {
      scrollView.addSubview(scrollbar, positioned: .above, relativeTo: nil)
      return
    }
    let views = scrollView.subviews
    guard views.last !== scrollbar else { return }
    var order = Dictionary(
      uniqueKeysWithValues: views.enumerated().map { (ObjectIdentifier($0.element), $0.offset) })
    order[ObjectIdentifier(scrollbar)] = views.count
    withUnsafeMutablePointer(to: &order) { pointer in
      scrollView.sortSubviews(
        { lhs, rhs, context in
          let indices = context!.assumingMemoryBound(to: [ObjectIdentifier: Int].self).pointee
          let left = indices[ObjectIdentifier(lhs)]!
          let right = indices[ObjectIdentifier(rhs)]!
          if left == right { return .orderedSame }
          return left < right ? .orderedAscending : .orderedDescending
        }, context: pointer)
    }
  }
}

@MainActor
final class ExplorerScrollHoverTracker: NSResponder {
  weak var controller: ExplorerScrollController?

  override func mouseEntered(with event: NSEvent) {
    guard let controller, event.trackingArea === controller.hoverArea else { return }
    controller.scrollbar.hover(true)
  }

  override func mouseExited(with event: NSEvent) {
    guard let controller, event.trackingArea === controller.hoverArea else { return }
    controller.scrollbar.hover(false)
  }

  override func mouseMoved(with event: NSEvent) {
    guard let controller, let scrollView = controller.scrollView else { return }
    let point = scrollView.convert(event.locationInWindow, from: nil)
    controller.scrollbar.hover(scrollView.bounds.contains(point))
  }
}
