import AppKit
import OrbeEditorCore

final class RowListScrollbar: NSView {
  var onScroll: ((CGFloat) -> Void)?
  private var visibility = ScrollbarVisibility()
  private var metrics: SidebarScrollbar.Metrics?
  private var shown = false
  private var pointerOver = false
  private var grab: (y: CGFloat, geometry: ScrollbarGeometry)?
  private var pendingHide: DispatchWorkItem?

  override init(frame: NSRect) {
    super.init(frame: frame)
    alphaValue = 0
    addTrackingArea(
      NSTrackingArea(
        rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
        owner: self))
  }
  required init?(coder: NSCoder) { fatalError("not supported") }

  override func draw(_ dirtyRect: NSRect) {
    SidebarScrollbar.thumbColor(pointerOver: pointerOver, dragging: grab != nil).setFill()
    bounds.fill()
  }

  func reflect(_ metrics: SidebarScrollbar.Metrics) {
    if let previous = self.metrics, previous.position != metrics.position {
      visibility.noteChange(at: SidebarScrollbar.now)
    }
    self.metrics = metrics
    let geometry = metrics.geometry
    if geometry.isNeeded, let track = superview?.bounds {
      let width = Theme.Layout.editorSidebarScrollbar
      frame = NSRect(
        x: track.maxX - width, y: track.minY + geometry.sliderPosition, width: width,
        height: geometry.sliderLength)
    }
    refresh()
  }

  func hover(_ inside: Bool) {
    visibility.hover(inside, at: SidebarScrollbar.now)
    refresh()
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    shown ? super.hitTest(point) : nil
  }

  override func mouseEntered(with event: NSEvent) {
    pointerOver = true
    needsDisplay = true
  }

  override func mouseExited(with event: NSEvent) {
    pointerOver = false
    needsDisplay = true
  }

  override func mouseDown(with event: NSEvent) {
    guard let metrics else { return }
    grab = (event.locationInWindow.y, metrics.geometry)
    visibility.drag(true, at: SidebarScrollbar.now)
    needsDisplay = true
    refresh()
  }

  override func mouseDragged(with event: NSEvent) {
    guard let grab else { return }
    onScroll?(grab.geometry.position(afterDragging: grab.y - event.locationInWindow.y))
  }

  override func mouseUp(with event: NSEvent) {
    guard grab != nil else { return }
    grab = nil
    let now = SidebarScrollbar.now
    visibility.drag(false, at: now)
    if let list = superview {
      visibility.hover(
        list.bounds.contains(list.convert(event.locationInWindow, from: nil)), at: now)
    }
    needsDisplay = true
    refresh()
  }

  private func refresh() {
    let now = SidebarScrollbar.now
    let display = visibility.display(at: now, hideDelay: Theme.Motion.editorScrollbarHideDelay)
    let next = display.isShown && (metrics?.geometry.isNeeded ?? false)
    if next != shown {
      shown = next
      let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
      NSAnimationContext.runAnimationGroup { context in
        context.duration = SidebarScrollbar.fadeDuration(toShown: next, reduceMotion: reduceMotion)
        context.timingFunction = CAMediaTimingFunction(name: .linear)
        animator().alphaValue = next ? 1 : 0
      }
    }
    pendingHide?.cancel()
    pendingHide = nil
    guard let hidesAt = display.hidesAt else { return }
    let work = DispatchWorkItem { [weak self] in self?.refresh() }
    pendingHide = work
    DispatchQueue.main.asyncAfter(deadline: .now() + max(0, hidesAt - now), execute: work)
  }
}
