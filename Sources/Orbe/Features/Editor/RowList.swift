import AppKit

@MainActor
protocol RowListSource: AnyObject {
  associatedtype RowView: ListRowView
  associatedtype Selection: Hashable
  associatedtype Rows

  var rows: Rows { get }
  func rowCount(in rows: Rows) -> Int
  func makeRowView() -> RowView
  func rowHeights(in rows: Rows) -> [CGFloat]?
  func rowMetrics(in rows: Rows) -> RowListMetrics?
  func show(_ row: Int, of rows: Rows, in view: RowView, emoji: NSFont?)
  func row(of selection: Selection, in rows: Rows) -> Int?
  func prepareRows(for appearance: NSAppearance)

  var acceptsFocus: Bool { get }
  var wantsFocus: Bool { get }
  func focusRequestDidApply()
  func focusDidChange(_ focused: Bool)

  func perform(_ key: RowListKey, in rows: Rows)
  func keyDidRelease()
  func click(_ row: Int, in rows: Rows)
  func doubleClick(_ row: Int, in rows: Rows)
  func press(_ row: Int, control: Int, in rows: Rows) -> RowListAnchor<Selection>?
  func select(_ row: Int, in rows: Rows)
  func menu(for row: Int, in rows: Rows) -> RowListMenu<Rows>?
}

extension RowListSource {
  var acceptsFocus: Bool { true }
  func rowHeights(in rows: Rows) -> [CGFloat]? { nil }
  func rowMetrics(in rows: Rows) -> RowListMetrics? { nil }
  func press(_ row: Int, control: Int, in rows: Rows) -> RowListAnchor<Selection>? { nil }
  func menu(for row: Int, in rows: Rows) -> RowListMenu<Rows>? { nil }
}

extension RowListSource where Selection == Never {
  var acceptsFocus: Bool { false }
  var wantsFocus: Bool { false }
  func focusRequestDidApply() {}
  func focusDidChange(_ focused: Bool) {}
  func row(of selection: Never, in rows: Rows) -> Int? {}
  func perform(_ key: RowListKey, in rows: Rows) {}
  func keyDidRelease() {}
  func doubleClick(_ row: Int, in rows: Rows) {}
  func select(_ row: Int, in rows: Rows) {}
}

struct RowListAnchor<ID: Hashable> {
  let pressed: ID
  let successor: ID?
}

struct RowListMenu<Rows> {
  let menu: NSMenu
  let row: (Rows) -> Int?
}

struct RowListKey: Equatable {
  enum Action {
    case up, down
    case left, right
    case enter, escape
  }

  let action: Action
  let isRepeat: Bool
}

final class RowList<Source: RowListSource>: NSScrollView {
  private enum SelectionPhase {
    case awaitingUpdate, restoring, active
  }

  let list: RowListView<Source>
  let scrollbar = SidebarScrollbar()
  private var hoverArea: NSTrackingArea?
  private var rowsVersion: Int?
  private var selection: Source.Selection?
  private var revealVersion: Int?
  private var selectionPhase = SelectionPhase.awaitingUpdate
  private var pendingReveal: (selection: Source.Selection, centered: Bool)?

  init(source: Source, rowHeight: CGFloat, trailingSpace: Bool = true) {
    list = RowListView(source: source, rowHeight: rowHeight, trailingSpace: trailingSpace)
    super.init(frame: .zero)
    documentView = list
    drawsBackground = false
    borderType = .noBorder
    hasVerticalScroller = false
    hasHorizontalScroller = false
    automaticallyAdjustsContentInsets = false
    addSubview(scrollbar)
    scrollbar.onVerticalDrag = { [weak list] in list?.releaseAnchor() }
    scrollbar.onScroll = { [weak list] position in list?.scroll(NSPoint(x: 0, y: position)) }
    let hoverArea = NSTrackingArea(
      rect: .zero,
      options: [
        .mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect,
        .enabledDuringMouseDrag,
      ],
      owner: self)
    addTrackingArea(hoverArea)
    self.hoverArea = hoverArea
  }
  required init?(coder: NSCoder) { fatalError("not supported") }

  func update(
    rowsVersion: Int, selection: Source.Selection?, revealVersion: Int? = nil, emoji: NSFont?,
    wantsFocus: Bool
  ) {
    if selectionPhase == .awaitingUpdate { selectionPhase = .restoring }
    if rowsVersion != self.rowsVersion || emoji !== list.emoji {
      self.rowsVersion = rowsVersion
      list.emoji = emoji
      list.reloadRows()
    }
    list.selectedRow = selection.flatMap(list.row(of:))
    let reveals =
      revealVersion.map { $0 != self.revealVersion } ?? (selection != self.selection)
    self.revealVersion = revealVersion
    if selection != self.selection || reveals {
      self.selection = selection
      pendingReveal = reveals ? selection.map { ($0, false) } : nil
    }
    if selectionPhase == .restoring || pendingReveal != nil { applyPendingReveal() }
    if wantsFocus {
      DispatchQueue.main.async { [weak self] in self?.list.applyFocusRequest() }
    }
  }

  func center(_ selection: Source.Selection) {
    pendingReveal = (selection, true)
    applyPendingReveal()
  }

  private func applyPendingReveal() {
    if let pending = pendingReveal {
      guard contentSize.height > 0 else { return }
      pendingReveal = nil
      if let row = list.row(of: pending.selection) {
        if pending.centered { list.scrollRowToCenter(row) } else { list.scrollRowToVisible(row) }
      }
    }
    reflectScrollbar()
    selectionPhase = .active
  }

  override func tile() {
    super.tile()
    list.fitWidth(to: contentSize.width)
    list.holdAnchor()
    list.layoutRows()
    if pendingReveal != nil { applyPendingReveal() } else { reflectScrollbar() }
  }

  override func reflectScrolledClipView(_ clipView: NSClipView) {
    super.reflectScrolledClipView(clipView)
    list.layoutRows()
    list.updatePointer()
    reflectScrollbar()
  }

  private func reflectScrollbar() {
    guard contentSize.height > 0, pendingReveal == nil else { return }
    let metrics = SidebarScrollbar.Metrics(
      position: contentView.bounds.minY, total: list.frame.height, visible: contentSize.height)
    scrollbar.reflect(metrics, notesChange: window != nil && selectionPhase != .restoring)
  }

  override func scrollWheel(with event: NSEvent) {
    list.releaseAnchor()
    super.scrollWheel(with: event)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil { selectionPhase = .awaitingUpdate }
    list.releaseAnchor()
    scrollbar.hover(false)
    list.pointerMoved(inside: false)
  }

  override func mouseMoved(with event: NSEvent) {
    super.mouseMoved(with: event)
    let inside = bounds.contains(convert(event.locationInWindow, from: nil))
    scrollbar.hover(inside)
    if !inside { list.releaseAnchor() }
    list.pointerMoved(inside: inside)
  }

  override func mouseEntered(with event: NSEvent) {
    guard event.trackingArea === hoverArea else { return super.mouseEntered(with: event) }
    scrollbar.hover(true)
    list.pointerMoved(inside: true)
  }

  override func mouseExited(with event: NSEvent) {
    guard event.trackingArea === hoverArea else { return super.mouseExited(with: event) }
    scrollbar.hover(false)
    list.releaseAnchor()
    list.pointerMoved(inside: false)
  }
}
