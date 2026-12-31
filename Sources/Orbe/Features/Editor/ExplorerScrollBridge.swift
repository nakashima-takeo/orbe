import AppKit
import SwiftUI

@MainActor
final class ExplorerScrollController {
  enum PendingMove: Equatable {
    case offset(CGFloat)
    case revealSelection
    case revealRow(id: String, centered: Bool)
  }

  private static let maxSettleAttempts = 4

  let tree: FileTree
  let scrollbar = SidebarScrollbar()
  var hoverArea: NSTrackingArea?
  var hoverTracker: ExplorerScrollHoverTracker?
  var lastRawPosition: CGFloat?
  var hasDeferredUserScrollChange = false
  private var isPendingInitialMove: Bool
  private var pendingMove: PendingMove?
  private var settleAttempts = 0
  private var lastSettlingContentHeight: CGFloat?
  private(set) weak var scrollView: NSScrollView?
  private weak var observedDocumentView: NSView?
  private var scrollObservers: [NSObjectProtocol] = []
  private var documentObserver: NSObjectProtocol?
  private var scheduleGeneration: UInt64 = 0
  private var isScheduled = false
  private var isApplyingMove = false

  init(tree: FileTree) {
    self.tree = tree
    if let selected = tree.selected, selected != tree.scrolledSelection {
      pendingMove = .revealSelection
    } else if tree.scrollOffset > 0 {
      pendingMove = .offset(tree.scrollOffset)
    }
    isPendingInitialMove = pendingMove != nil
    scrollbar.onScroll = { [weak self] offset in self?.scrollTo(offset: offset) }
  }

  deinit {
    let center = NotificationCenter.default
    for token in scrollObservers { center.removeObserver(token) }
    if let documentObserver { center.removeObserver(documentObserver) }
    if Thread.isMainThread {
      MainActor.assumeIsolated { teardownScrollbar() }
    } else {
      DispatchQueue.main.async { [scrollView, hoverArea, hoverTracker, scrollbar] in
        withExtendedLifetime(hoverTracker) {
          Self.removeScrollbar(scrollbar, from: scrollView, area: hoverArea)
        }
      }
    }
  }

  func request(_ move: PendingMove) {
    if case .revealRow(let id, false) = move, pendingMove == .revealRow(id: id, centered: true) {
      scheduleMoveIfNeeded()
      return
    }
    cancelPendingMove()
    pendingMove = move
    scheduleMoveIfNeeded()
  }

  private func requestInitialReveal() {
    request(.revealSelection)
    isPendingInitialMove = true
  }

  func selectionDidChange(wasLoaded: Bool) {
    if !wasLoaded || !tree.hasLoadedEntries {
      if tree.selected != nil {
        requestInitialReveal()
      } else {
        cancelPendingMove()
        tree.scrolledSelection = nil
      }
      return
    }
    if let id = tree.selectedRowID {
      request(.revealRow(id: id, centered: false))
    } else {
      cancelPendingSelectionMove()
      tree.scrolledSelection = nil
    }
  }

  func scrollTo(offset: CGFloat) {
    cancelPendingMove()
    guard let scrollView, scrollView.window != nil, scrollView.documentView != nil else { return }
    applyScroll(to: offset, in: scrollView)
    recordCurrentOffset()
  }

  func cancelPendingMove() {
    pendingMove = nil
    isPendingInitialMove = false
    hasDeferredUserScrollChange = false
    settleAttempts = 0
    lastSettlingContentHeight = nil
  }

  private func cancelPendingSelectionMove() {
    switch pendingMove {
    case .revealSelection:
      cancelPendingMove()
    case .revealRow(let id, _) where id != tree.input.map(FileTree.inputRowID):
      cancelPendingMove()
    case .revealRow, .offset, nil:
      break
    }
  }

  func userDidInteract() {
    guard pendingMove != nil else { return }
    let deferred = hasDeferredUserScrollChange
    cancelPendingMove()
    recordCurrentOffset()
    if deferred { scrollbar.noteChange() }
  }

  func attach(_ scrollView: NSScrollView) {
    if self.scrollView === scrollView {
      ensureScrollbarOnTop(in: scrollView)
      if refreshDocumentObserver() || !scrollbar.hasMetrics {
        reflectScrollbar(notesChange: false)
      }
      scheduleMoveIfNeeded()
      return
    }
    detach()
    self.scrollView = scrollView
    let clipView = scrollView.contentView
    clipView.postsBoundsChangedNotifications = true
    clipView.postsFrameChangedNotifications = true
    scrollView.postsFrameChangedNotifications = true
    scrollObservers = [
      observe(NSView.boundsDidChangeNotification, on: clipView) { $0.handleBoundsDidChange() },
      observe(NSView.frameDidChangeNotification, on: clipView) { $0.handleFrameDidChange() },
      observe(NSView.frameDidChangeNotification, on: scrollView) { $0.handleFrameDidChange() },
      observe(NSScrollView.willStartLiveScrollNotification, on: scrollView) {
        $0.userDidInteract()
      },
      observe(NSScrollView.didLiveScrollNotification, on: scrollView) { $0.userDidInteract() },
    ]
    refreshDocumentObserver()
    installScrollbar(in: scrollView)
    if pendingMove == nil, tree.selected == nil { tree.scrolledSelection = nil }
    scheduleMoveIfNeeded()
  }

  func detach() {
    let center = NotificationCenter.default
    for token in scrollObservers { center.removeObserver(token) }
    scrollObservers.removeAll()
    if let documentObserver { center.removeObserver(documentObserver) }
    documentObserver = nil
    teardownScrollbar()
    scrollView = nil
    observedDocumentView = nil
    isScheduled = false
    scheduleGeneration &+= 1
  }

  func scheduleMoveIfNeeded() {
    guard pendingMove != nil, !isScheduled, scrollView != nil else { return }
    isScheduled = true
    let generation = scheduleGeneration
    DispatchQueue.main.async { [weak self] in
      guard let self, self.scheduleGeneration == generation else { return }
      self.isScheduled = false
      self.applyMoveIfReady()
    }
  }

  private func observe(
    _ name: Notification.Name, on view: NSView,
    perform: @escaping @MainActor (ExplorerScrollController) -> Void
  ) -> NSObjectProtocol {
    let center = NotificationCenter.default
    return center.addObserver(forName: name, object: view, queue: nil) { [weak self] _ in
      MainActor.assumeIsolated {
        if let self { perform(self) }
      }
    }
  }

  @discardableResult
  private func refreshDocumentObserver() -> Bool {
    guard let scrollView else { return false }
    let document = scrollView.documentView
    guard document !== observedDocumentView else { return false }
    if let documentObserver { NotificationCenter.default.removeObserver(documentObserver) }
    observedDocumentView = document
    document?.postsFrameChangedNotifications = true
    documentObserver = document.map { view in
      observe(NSView.frameDidChangeNotification, on: view) { $0.handleFrameDidChange() }
    }
    return true
  }

  private func handleFrameDidChange() {
    refreshDocumentObserver()
    reflectScrollbar(notesChange: !isPendingInitialMove)
    scheduleMoveIfNeeded()
  }

  private func handleBoundsDidChange() {
    guard let scrollView else { return }
    let rawY = scrollView.contentView.bounds.minY
    if isPendingInitialMove, !isApplyingMove, let lastRawPosition, lastRawPosition != rawY {
      hasDeferredUserScrollChange = true
    }
    if !isApplyingMove, pendingMove == nil { recordCurrentOffset() }
    reflectScrollbar(notesChange: !isPendingInitialMove)
  }
}

private extension ExplorerScrollController {
  func recordCurrentOffset() {
    guard let scrollView, scrollView.window != nil, let document = scrollView.documentView else {
      return
    }
    let visible = scrollView.contentView.bounds
    let contentHeight = document.frame.height
    guard visible.width > 0, visible.height > 0, contentHeight > 0 else { return }
    let maxOffset = max(0, contentHeight - visible.height)
    let offset = min(maxOffset, max(0, scrollView.documentVisibleRect.minY))
    tree.scrollOffset = offset
    tree.scrolledSelection = tree.selected
  }

  func applyMoveIfReady() {
    guard pendingMove != nil, let scrollView, scrollView.window != nil else { return }
    scrollView.layoutSubtreeIfNeeded()
    if refreshDocumentObserver() { reflectScrollbar(notesChange: false) }
    guard let move = pendingMove, tree.hasLoadedEntries, let document = scrollView.documentView
    else { return }
    let visible = scrollView.contentView.bounds
    let contentHeight = document.frame.height
    guard visible.width > 0, visible.height > 0, contentHeight > 0 else { return }

    let desiredY = targetOffset(for: move, in: scrollView, visibleHeight: visible.height)
    guard let desiredY else {
      cancelPendingMove()
      recordCurrentOffset()
      return
    }
    let actualMaxOffset = max(0, contentHeight - visible.height)
    if actualMaxOffset >= desiredY - 1 {
      applyScroll(to: max(0, desiredY), in: scrollView)
      cancelPendingMove()
      recordCurrentOffset()
      return
    }
    guard actualMaxOffset > 0 else { return }
    applyScroll(to: actualMaxOffset, in: scrollView)
    let isStationary = lastSettlingContentHeight.map { abs(contentHeight - $0) <= 1 } ?? false
    if isStationary || settleAttempts >= Self.maxSettleAttempts {
      cancelPendingMove()
      recordCurrentOffset()
    } else {
      lastSettlingContentHeight = contentHeight
      settleAttempts += 1
      scheduleMoveIfNeeded()
    }
  }

  func targetOffset(
    for move: PendingMove, in scrollView: NSScrollView, visibleHeight: CGFloat
  ) -> CGFloat? {
    if case .offset(let y) = move, y <= 0 { return 0 }
    let rows = tree.rows
    let rowHeight = Theme.Layout.editorRow
    let idealMaxOffset = max(0, CGFloat(rows.count + 1) * rowHeight - visibleHeight)
    switch move {
    case .offset(let y):
      return min(idealMaxOffset, max(0, y))
    case .revealSelection:
      guard let selectedID = tree.selectedRowID,
        let index = rows.firstIndex(where: { $0.id == selectedID })
      else { return nil }
      return centeredOffset(
        index: index, rowHeight: rowHeight, visibleHeight: visibleHeight, maxOffset: idealMaxOffset)
    case .revealRow(let id, let centered):
      guard let index = rows.firstIndex(where: { $0.id == id }) else { return nil }
      if centered {
        return centeredOffset(
          index: index, rowHeight: rowHeight, visibleHeight: visibleHeight,
          maxOffset: idealMaxOffset)
      }
      return visibleOffset(
        index: index, rowHeight: rowHeight, visibleMinY: scrollView.documentVisibleRect.minY,
        visibleHeight: visibleHeight, maxOffset: idealMaxOffset)
    }
  }

  func centeredOffset(
    index: Int, rowHeight: CGFloat, visibleHeight: CGFloat, maxOffset: CGFloat
  ) -> CGFloat {
    min(maxOffset, max(0, (CGFloat(index) + 0.5) * rowHeight - visibleHeight / 2))
  }

  func visibleOffset(
    index: Int, rowHeight: CGFloat, visibleMinY: CGFloat, visibleHeight: CGFloat,
    maxOffset: CGFloat
  ) -> CGFloat? {
    let rowTop = CGFloat(index) * rowHeight
    let rowBottom = rowTop + rowHeight
    let visibleMaxY = visibleMinY + visibleHeight
    if rowTop >= visibleMinY && rowBottom <= visibleMaxY { return nil }
    let target =
      rowTop < visibleMinY || visibleHeight < rowHeight ? rowTop : rowBottom - visibleHeight
    return min(maxOffset, max(0, target))
  }

  func applyScroll(to y: CGFloat, in scrollView: NSScrollView) {
    isApplyingMove = true
    let clipView = scrollView.contentView
    let target = NSRect(
      origin: NSPoint(x: clipView.bounds.origin.x, y: y), size: clipView.bounds.size)
    clipView.scroll(to: clipView.constrainBoundsRect(target).origin)
    scrollView.reflectScrolledClipView(clipView)
    isApplyingMove = false
  }
}

struct ExplorerScrollBridge: NSViewRepresentable {
  let controller: ExplorerScrollController

  func makeNSView(context: Context) -> ProbeView { ProbeView(controller: controller) }

  func updateNSView(_ view: ProbeView, context: Context) {
    view.resolveScrollView()
  }

  static func dismantleNSView(_ view: ProbeView, coordinator: ()) {
    view.detach()
  }

  final class ProbeView: NSView {
    private let controller: ExplorerScrollController
    private weak var attachedScrollView: NSScrollView?

    init(controller: ExplorerScrollController) {
      self.controller = controller
      super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewWillMove(toSuperview newSuperview: NSView?) {
      if newSuperview == nil { detach() }
      super.viewWillMove(toSuperview: newSuperview)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      if newWindow == nil { detach() }
      super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToSuperview() {
      super.viewDidMoveToSuperview()
      resolveScrollView()
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      resolveScrollView()
    }

    func detach() {
      attachedScrollView = nil
      controller.detach()
    }

    func resolveScrollView() {
      guard window != nil, let resolved = enclosingScrollView else {
        if attachedScrollView != nil { detach() }
        return
      }
      if resolved !== attachedScrollView {
        if attachedScrollView != nil { detach() }
        attachedScrollView = resolved
      }
      controller.attach(resolved)
    }
  }
}
