import AppKit

final class PrListSource: RowListSource {
  let panel: PrPanel
  var language = Language.systemDefault

  init(panel: PrPanel) {
    self.panel = panel
  }

  var rows: PrLayout { panel.layout }

  func rowCount(in layout: PrLayout) -> Int { layout.items.count }

  func rowHeights(in layout: PrLayout) -> [CGFloat]? {
    layout.items.map {
      $0 == .overview
        ? Theme.Layout.editorRow + Theme.Layout.editorPrOverviewRowGap : Theme.Layout.editorRow
    }
  }

  func makeRowView() -> PrRowView { PrRowView(frame: .zero) }

  func show(_ row: Int, of layout: PrLayout, in view: PrRowView, emoji: NSFont?) {
    let item = layout.items[row]
    view.show(item, facts: facts(of: item), language: language, emoji: emoji)
  }

  func row(of selection: PrRowID, in layout: PrLayout) -> Int? { layout.index[selection] }

  func prepareRows(for appearance: NSAppearance) {
    PrRowView.prepare(for: appearance)
  }

  var wantsFocus: Bool { panel.filesFocusRequest }

  func focusRequestDidApply() { panel.focusRequestDidApply() }

  func focusDidChange(_ focused: Bool) { panel.focusDidChange(focused) }

  func perform(_ key: RowListKey, in layout: PrLayout) {
    switch key.action {
    case .up: panel.moveSelection(by: -1, isRepeat: key.isRepeat, in: layout)
    case .down: panel.moveSelection(by: 1, isRepeat: key.isRepeat, in: layout)
    case .left: panel.moveLeft(in: layout)
    case .right: panel.moveRight(isRepeat: key.isRepeat, in: layout)
    case .enter: panel.activateSelection(in: layout)
    case .escape: panel.select(nil)
    }
  }

  func keyDidRelease() { panel.navigation.keyDidRelease() }

  func click(_ row: Int, in layout: PrLayout) { panel.click(row, in: layout) }

  func doubleClick(_ row: Int, in layout: PrLayout) { panel.doubleClick(row, in: layout) }

  func press(_ row: Int, control: Int, in layout: PrLayout) -> RowListAnchor<PrRowID>? {
    guard let control = PrControl(rawValue: control) else { return nil }
    return panel.press(row, control, in: layout)
  }

  func select(_ row: Int, in layout: PrLayout) {
    panel.select(layout.id(at: row))
  }

  func menu(for row: Int, in layout: PrLayout) -> RowListMenu<PrLayout>? {
    guard case .file(let path, _, _) = layout.items[row] else { return nil }
    let state = panel.state
    return panel.fileMenu(path).map {
      RowListMenu(menu: $0) { [panel] in
        panel.state === state ? $0.index[.file(path)] : nil
      }
    }
  }

  private func facts(of item: PrLayout.Item) -> PrRowView.Facts {
    let state = panel.state
    let viewed =
      switch item {
      case .folder(_, _, _, _, let files): panel.viewedCount(of: files)
      case .file(let path, _, _): state?.isViewed(path) == true ? 1 : 0
      case .overview: 0
      }
    let comments = if case .file(let path, _, _) = item { panel.commentCount(of: path) } else { 0 }
    return PrRowView.Facts(viewed: viewed, asTree: panel.asTree, comments: comments)
  }
}
