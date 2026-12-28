import AppKit

final class SurfaceScrollView: NSView {
  private let scrollView = NSScrollView()
  private let documentView = NSView()
  let surfaceView: SurfaceView
  private var observers: [NSObjectProtocol] = []
  private var isLiveScrolling = false

  private var lastSentRow: Int?

  private var notice: TerminalStatusNotice?
  private var statusFront: TerminalStatusFront?
  var onRecover: (() -> Void)?

  var focusTarget: NSView {
    if let statusFront, statusFront.acceptsFirstResponder { return statusFront }
    return surfaceView
  }

  init(surfaceView: SurfaceView) {
    self.surfaceView = surfaceView
    super.init(frame: .zero)

    scrollView.hasVerticalScroller = true
    scrollView.hasHorizontalScroller = false
    scrollView.autohidesScrollers = false
    scrollView.usesPredominantAxisScrolling = true
    scrollView.scrollerStyle = .overlay
    scrollView.drawsBackground = false
    scrollView.contentView.clipsToBounds = false

    documentView.frame = .zero
    scrollView.documentView = documentView
    documentView.addSubview(surfaceView)

    addSubview(scrollView)

    surfaceView.onScrollbarUpdate = { [weak self] in self?.synchronizeScrollView() }

    scrollView.contentView.postsBoundsChangedNotifications = true
    observe(NSView.boundsDidChangeNotification, scrollView.contentView) { [weak self] in
      self?.synchronizeSurfaceView()
    }
    observe(NSScrollView.willStartLiveScrollNotification, scrollView) { [weak self] in
      self?.isLiveScrolling = true
    }
    observe(NSScrollView.didEndLiveScrollNotification, scrollView) { [weak self] in
      self?.isLiveScrolling = false
    }
    observe(NSScrollView.didLiveScrollNotification, scrollView) { [weak self] in
      self?.handleLiveScroll()
    }
    observe(NSScroller.preferredScrollerStyleDidChangeNotification, nil) { [weak self] in
      self?.scrollView.scrollerStyle = .overlay
    }
  }

  required init?(coder: NSCoder) { fatalError("not supported") }

  deinit { observers.forEach { NotificationCenter.default.removeObserver($0) } }

  func show(_ status: TerminalStatus) {
    notice = TerminalStatusNotice(status)
    syncStatusFront()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    syncStatusFront()
  }

  private func syncStatusFront() {
    guard let window else { return }
    let focused = window.firstResponder as? NSView
    let previous = statusFront
    if let notice {
      let front = statusFront ?? makeStatusFront(notice)
      front.rootView.notice = notice
      statusFront = front
    } else {
      statusFront?.removeFromSuperview()
      statusFront = nil
    }
    scrollView.alphaValue = notice == nil ? 1 : 0
    guard let focused else { return }
    let target = focusTarget
    // 表示で隠れた検索欄も、入力を受けたままにしない。
    let left: NSView? = notice == nil ? previous : self
    if let left, focused.isDescendant(of: left) { window.makeFirstResponder(target) }
  }

  private func makeStatusFront(_ notice: TerminalStatusNotice) -> TerminalStatusFront {
    let front = TerminalStatusFront(
      rootView: TerminalStatusView(
        notice: notice, translucency: surfaceView.chromeTranslucency ?? ChromeTranslucency(),
        localization: surfaceView.localization ?? LocalizationStore(language: .systemDefault),
        onRecover: { [weak self] in self?.onRecover?() }))
    front.onClick = { [weak self] in
      guard let self else { return }
      window?.makeFirstResponder(focusTarget)
    }
    front.onWindowCommand = { [weak self] in self?.surfaceView.onWindowCommand?($0) }
    front.frame = bounds
    front.autoresizingMask = [.width, .height]
    addSubview(front)
    return front
  }

  private func observe(_ name: Notification.Name, _ object: Any?, _ body: @escaping () -> Void) {
    observers.append(
      NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { _ in
        body()
      })
  }

  override var safeAreaInsets: NSEdgeInsets { NSEdgeInsetsZero }

  override func layout() {
    super.layout()
    scrollView.frame = bounds
    surfaceView.frame.size = scrollView.bounds.size
    documentView.frame.size.width = scrollView.bounds.width
    synchronizeScrollView()
    synchronizeSurfaceView()
  }

  private func synchronizeSurfaceView() {
    surfaceView.frame.origin = scrollView.contentView.documentVisibleRect.origin
  }

  private func synchronizeScrollView() {
    documentView.frame.size.height = documentHeight()

    if !isLiveScrolling {
      let cellHeight = surfaceView.cellSize.height
      if cellHeight > 0, let scrollbar = surfaceView.scrollbar {
        let offsetY = CGFloat(scrollbar.total - scrollbar.offset - scrollbar.len) * cellHeight
        scrollView.contentView.scroll(to: CGPoint(x: 0, y: offsetY))
        lastSentRow = scrollbar.offset
      }
    }

    scrollView.reflectScrolledClipView(scrollView.contentView)
  }

  private func handleLiveScroll() {
    let cellHeight = surfaceView.cellSize.height
    guard cellHeight > 0 else { return }

    let visibleRect = scrollView.contentView.documentVisibleRect
    let scrollOffset = documentView.frame.height - visibleRect.origin.y - visibleRect.height
    let row = Int(scrollOffset / cellHeight)

    guard row != lastSentRow else { return }
    lastSentRow = row
    surfaceView.scrollToRow(row)
  }

  private func documentHeight() -> CGFloat {
    let contentHeight = scrollView.contentSize.height
    let cellHeight = surfaceView.cellSize.height
    if cellHeight > 0, let scrollbar = surfaceView.scrollbar {
      let documentGridHeight = CGFloat(scrollbar.total) * cellHeight
      let padding = contentHeight - (CGFloat(scrollbar.len) * cellHeight)
      return documentGridHeight + padding
    }
    return contentHeight
  }

  override func mouseMoved(with event: NSEvent) {
    guard NSScroller.preferredScrollerStyle == .legacy else { return }
    scrollView.flashScrollers()
  }

  override func updateTrackingAreas() {
    trackingAreas.forEach { removeTrackingArea($0) }
    super.updateTrackingAreas()
    guard let scroller = scrollView.verticalScroller else { return }
    addTrackingArea(
      NSTrackingArea(
        rect: convert(scroller.bounds, from: scroller),
        options: [.mouseMoved, .activeInKeyWindow], owner: self, userInfo: nil))
  }
}
