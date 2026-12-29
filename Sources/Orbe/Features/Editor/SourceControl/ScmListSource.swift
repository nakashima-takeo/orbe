import AppKit

final class ScmListSource: RowListSource {
  let panel: ScmPanel
  var language = Language.systemDefault

  init(panel: ScmPanel) {
    self.panel = panel
  }

  var rows: ScmLayout { panel.layout }

  func rowCount(in layout: ScmLayout) -> Int { layout.items.count }

  func makeRowView() -> ScmRowView { ScmRowView(frame: .zero) }

  func rowMetrics(in layout: ScmLayout) -> RowListMetrics? { layout.metrics }

  func show(_ row: Int, of layout: ScmLayout, in view: ScmRowView, emoji: NSFont?) {
    view.show(layout.items[row], language: language, emoji: emoji)
  }

  func row(of selection: ScmRowID, in layout: ScmLayout) -> Int? { layout.index[selection] }

  func prepareRows(for appearance: NSAppearance) {
    ScmRowView.prepare(for: appearance)
  }

  var wantsFocus: Bool { panel.wantsChangesListFocus }

  func focusRequestDidApply() { panel.listFocusRequestDidApply() }

  func focusDidChange(_ focused: Bool) { panel.listFocusDidChange(focused) }

  func perform(_ key: RowListKey, in layout: ScmLayout) {
    switch key.action {
    case .up: panel.moveSelection(by: -1, isRepeat: key.isRepeat, in: layout)
    case .down: panel.moveSelection(by: 1, isRepeat: key.isRepeat, in: layout)
    case .left: panel.moveLeft(isRepeat: key.isRepeat)
    case .right: panel.moveRight(isRepeat: key.isRepeat, in: layout)
    case .enter: panel.activateSelection()
    case .escape: panel.select(nil)
    }
  }

  func keyDidRelease() { panel.navigation.keyDidRelease() }

  func click(_ row: Int, in layout: ScmLayout) { panel.click(row, in: layout) }

  func doubleClick(_ row: Int, in layout: ScmLayout) { panel.doubleClick(row, in: layout) }

  func press(_ row: Int, control: Int, in layout: ScmLayout) -> RowListAnchor<ScmRowID>? {
    guard let control = ScmControl(rawValue: control) else { return nil }
    return panel.press(row, control, in: layout)
  }

  func select(_ row: Int, in layout: ScmLayout) {
    if let id = layout.id(at: row) { panel.select(id) }
  }

  func menu(for row: Int, in layout: ScmLayout) -> RowListMenu<ScmLayout>? {
    guard let id = layout.id(at: row) else { return nil }
    return panel.menu(id).map { RowListMenu(menu: $0) { $0.index[id] } }
  }
}
