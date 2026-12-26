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
  private var pendingMove: PendingMove?
  private var eventAtMoveRequest: NSEvent?
  private var settleAttempts = 0
  private var lastSettlingContentHeight: CGFloat?
  private var lastObservedOffsetY: CGFloat = 0
  private weak var scrollView: NSScrollView?
  private weak var observedDocumentView: NSView?
  private var scrollObservers: [NSObjectProtocol] = []
  private var documentObserver: NSObjectProtocol?
  private var scheduleGeneration: UInt64 = 0
  private var isScheduled = false
  private var isApplyingMove = false

  init(tree: FileTree) {
    self.tree = tree
    let selected = tree.selected
    if selected != nil && selected != tree.scrolledSelection {
      pendingMove = .revealSelection
      eventAtMoveRequest = NSApp?.currentEvent
    } else if tree.scrollOffset > 0 {
      pendingMove = .offset(tree.scrollOffset)
      eventAtMoveRequest = NSApp?.currentEvent
    }
  }

  deinit {
    let center = NotificationCenter.default
    for token in scrollObservers { center.removeObserver(token) }
    if let documentObserver { center.removeObserver(documentObserver) }
  }

  var hasPendingMove: Bool { pendingMove != nil }

  func request(_ move: PendingMove) {
    if case .revealRow(let id, false) = move, pendingMove == .revealRow(id: id, centered: true) {
      scheduleMoveIfNeeded()
      return
    }
    pendingMove = move
    eventAtMoveRequest = NSApp?.currentEvent
    settleAttempts = 0
    lastSettlingContentHeight = nil
    scheduleMoveIfNeeded()
  }

  func scrollTo(offset: CGFloat) {
    cancelPendingMove()
    guard let scrollView, scrollView.window != nil, scrollView.documentView != nil else { return }
    applyScroll(to: offset, in: scrollView)
    recordCurrentOffset()
  }

  func cancelPendingMove() {
    pendingMove = nil
    eventAtMoveRequest = nil
    settleAttempts = 0
    lastSettlingContentHeight = nil
  }

  func attach(_ scrollView: NSScrollView) {
    if self.scrollView === scrollView {
      refreshDocumentObserver()
      scheduleMoveIfNeeded()
      return
    }
    detach()
    self.scrollView = scrollView
    lastObservedOffsetY = scrollView.documentVisibleRect.minY
    let clipView = scrollView.contentView
    clipView.postsBoundsChangedNotifications = true
    clipView.postsFrameChangedNotifications = true
    let center = NotificationCenter.default
    scrollObservers = [
      center.addObserver(
        forName: NSView.boundsDidChangeNotification, object: clipView, queue: nil
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.handleBoundsDidChange() }
      },
      center.addObserver(
        forName: NSView.frameDidChangeNotification, object: clipView, queue: nil
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          self?.refreshDocumentObserver()
          self?.scheduleMoveIfNeeded()
        }
      },
      center.addObserver(
        forName: NSScrollView.willStartLiveScrollNotification, object: scrollView, queue: nil
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.cancelPendingMove() }
      },
    ]
    refreshDocumentObserver()
    scheduleMoveIfNeeded()
  }

  func detach() {
    let center = NotificationCenter.default
    for token in scrollObservers { center.removeObserver(token) }
    scrollObservers.removeAll()
    if let documentObserver {
      center.removeObserver(documentObserver)
      self.documentObserver = nil
    }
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

  private func refreshDocumentObserver() {
    guard let scrollView else { return }
    let document = scrollView.documentView
    guard document !== observedDocumentView else { return }
    if let documentObserver {
      NotificationCenter.default.removeObserver(documentObserver)
      self.documentObserver = nil
    }
    observedDocumentView = document
    guard let document else { return }
    document.postsFrameChangedNotifications = true
    documentObserver = NotificationCenter.default.addObserver(
      forName: NSView.frameDidChangeNotification, object: document, queue: nil
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.scheduleMoveIfNeeded() }
    }
  }

  private func handleBoundsDidChange() {
    guard !isApplyingMove, let scrollView else { return }
    let currentY = scrollView.documentVisibleRect.minY
    let previousY = lastObservedOffsetY
    lastObservedOffsetY = currentY
    if pendingMove != nil {
      guard shouldCancelPendingMove(in: scrollView, from: previousY, to: currentY) else { return }
      cancelPendingMove()
    }
    recordCurrentOffset()
  }

  private func shouldCancelPendingMove(
    in scrollView: NSScrollView, from previousY: CGFloat, to currentY: CGFloat
  ) -> Bool {
    if let event = NSApp?.currentEvent, event.type == .scrollWheel, event !== eventAtMoveRequest,
      currentY != previousY
    {
      return true
    }
    guard currentY > 0, abs(currentY - previousY) >= 0.5 else { return false }
    if let actualMax = actualMaxOffset(in: scrollView),
      currentY < previousY, abs(currentY - actualMax) < 0.5
    {
      return false
    }
    return true
  }

  private func actualMaxOffset(in scrollView: NSScrollView) -> CGFloat? {
    guard let document = scrollView.documentView else { return nil }
    let visibleHeight = scrollView.contentView.bounds.height
    let contentHeight = document.frame.height
    guard visibleHeight > 0, contentHeight > 0 else { return nil }
    return max(0, contentHeight - visibleHeight)
  }

  private func recordCurrentOffset() {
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

  private func applyMoveIfReady() {
    guard pendingMove != nil, let scrollView, scrollView.window != nil else { return }
    scrollView.layoutSubtreeIfNeeded()
    refreshDocumentObserver()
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
    if desiredY <= 0 {
      applyScroll(to: 0, in: scrollView)
      cancelPendingMove()
      recordCurrentOffset()
      return
    }
    let actualMaxOffset = max(0, contentHeight - visible.height)
    if actualMaxOffset >= desiredY - 1 {
      applyScroll(to: desiredY, in: scrollView)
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

  private func targetOffset(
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

  private func centeredOffset(
    index: Int, rowHeight: CGFloat, visibleHeight: CGFloat, maxOffset: CGFloat
  ) -> CGFloat {
    min(maxOffset, max(0, (CGFloat(index) + 0.5) * rowHeight - visibleHeight / 2))
  }

  private func visibleOffset(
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

  private func applyScroll(to y: CGFloat, in scrollView: NSScrollView) {
    isApplyingMove = true
    let clipView = scrollView.contentView
    let target = NSRect(
      origin: NSPoint(x: clipView.bounds.origin.x, y: y), size: clipView.bounds.size)
    clipView.scroll(to: clipView.constrainBoundsRect(target).origin)
    scrollView.reflectScrolledClipView(clipView)
    lastObservedOffsetY = scrollView.documentVisibleRect.minY
    isApplyingMove = false
  }
}

struct ExplorerScrollBridge: NSViewRepresentable {
  let controller: ExplorerScrollController
  let rowCount: Int
  let hasLoadedEntries: Bool

  func makeNSView(context: Context) -> ProbeView { ProbeView(controller: controller) }

  func updateNSView(_ view: ProbeView, context: Context) {
    view.resolveScrollView()
    if controller.hasPendingMove { controller.scheduleMoveIfNeeded() }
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
