import AppKit
import OrbeEditorCore

final class SidebarScrollbar: NSView {
  struct Metrics {
    var position: CGFloat
    var total: CGFloat
    var visible: CGFloat

    var geometry: ScrollbarGeometry {
      let position = min(max(0, position), max(0, total - visible))
      return ScrollbarGeometry(
        visible: visible, total: total, position: position, trackLength: visible)
    }
  }

  private struct Grab {
    let startY: CGFloat
    var lastY: CGFloat
    let geometry: ScrollbarGeometry
  }

  static var now: Double { ProcessInfo.processInfo.systemUptime }

  static func thumbColor(pointerOver: Bool, dragging: Bool) -> NSColor {
    if dragging { return Theme.Color.editorScrollbarSliderActive }
    return pointerOver ? Theme.Color.editorScrollbarSliderHover : Theme.Color.editorScrollbarSlider
  }

  static func fadeDuration(toShown shown: Bool, reduceMotion: Bool) -> Double {
    if reduceMotion { return 0 }
    return shown ? Theme.Motion.editorSliderFadeIn : Theme.Motion.editorScrollbarFadeOut
  }

  var onVerticalDrag: (() -> Void)?
  var onScroll: ((CGFloat) -> Void)?
  var hasMetrics: Bool { metrics != nil }

  private var visibility = ScrollbarVisibility()
  private var metrics: Metrics?
  private var shown = false
  private var pointerOver = false
  private var grab: Grab?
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

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if newWindow == nil { clearTransientState() }
    super.viewWillMove(toWindow: newWindow)
  }

  func reset() {
    clearTransientState()
    metrics = nil
  }

  private func clearTransientState() {
    pendingHide?.cancel()
    pendingHide = nil
    grab = nil
    pointerOver = false
    visibility = ScrollbarVisibility()
    shown = false
    alphaValue = 0
    needsDisplay = true
  }

  override func draw(_ dirtyRect: NSRect) {
    Self.thumbColor(pointerOver: pointerOver, dragging: grab != nil).setFill()
    bounds.fill()
  }

  func reflect(_ metrics: Metrics, notesChange: Bool = true) {
    if notesChange, let previous = self.metrics, previous.position != metrics.position {
      visibility.noteChange(at: Self.now)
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

  func noteChange() {
    visibility.noteChange(at: Self.now)
    refresh()
  }

  func hover(_ inside: Bool) {
    if !inside, pointerOver {
      pointerOver = false
      needsDisplay = true
    }
    visibility.hover(inside, at: Self.now)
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

  override func rightMouseDown(with event: NSEvent) {}

  override func mouseDown(with event: NSEvent) {
    guard !event.modifierFlags.contains(.control), let metrics else { return }
    let y = event.locationInWindow.y
    grab = Grab(startY: y, lastY: y, geometry: metrics.geometry)
    visibility.drag(true, at: Self.now)
    needsDisplay = true
    refresh()
  }

  override func mouseDragged(with event: NSEvent) {
    let y = event.locationInWindow.y
    guard let grab, let metrics, y != grab.lastY else { return }
    self.grab?.lastY = y
    onVerticalDrag?()
    let delta = grab.startY - y
    let position =
      delta == 0 ? grab.geometry.position : grab.geometry.position(afterDragging: delta)
    if position != metrics.geometry.position { onScroll?(position) }
  }

  override func mouseUp(with event: NSEvent) {
    guard grab != nil else { return }
    grab = nil
    let now = Self.now
    visibility.drag(false, at: now)
    let sameWindow = event.window == nil || event.window === window
    if let list = superview {
      visibility.hover(
        sameWindow && list.bounds.contains(list.convert(event.locationInWindow, from: nil)),
        at: now)
    }
    pointerOver = sameWindow && bounds.contains(convert(event.locationInWindow, from: nil))
    needsDisplay = true
    refresh()
  }

  private func refresh() {
    let now = Self.now
    let display = visibility.display(at: now, hideDelay: Theme.Motion.editorScrollbarHideDelay)
    let next = display.isShown && (metrics?.geometry.isNeeded ?? false)
    if next != shown {
      shown = next
      let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
      NSAnimationContext.runAnimationGroup { context in
        context.duration = Self.fadeDuration(toShown: next, reduceMotion: reduceMotion)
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
