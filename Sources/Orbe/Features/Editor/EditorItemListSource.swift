import AppKit

final class EditorItemListSource: RowListSource {
  struct Rows {
    let rows: (any EditorItemListRows)?

    var count: Int { rows?.count ?? 0 }
  }

  private weak var itemList: EditorItemList?

  init(itemList: EditorItemList) {
    self.itemList = itemList
  }

  var rows: Rows { Rows(rows: itemList?.content?.rows) }

  func rowCount(in rows: Rows) -> Int { rows.count }

  func makeRowView() -> EditorItemListRowView { EditorItemListRowView(frame: .zero) }

  func show(_ row: Int, of rows: Rows, in view: EditorItemListRowView, emoji: NSFont?) {
    guard let all = rows.rows else { return }
    view.show(all.row(at: row), selectable: all.id(at: row) != nil, emoji: emoji)
  }

  func row(of selection: AnyHashable, in rows: Rows) -> Int? {
    rows.rows?.index(of: selection)
  }

  func prepareRows(for appearance: NSAppearance) {
    EditorItemListRowView.prepare(for: appearance)
  }

  var wantsFocus: Bool { itemList?.wantsFocus ?? false }

  func focusRequestDidApply() { itemList?.focusRequestDidApply() }

  func focusDidChange(_ focused: Bool) {
    if !focused { itemList?.focusDidLeave() }
  }

  func perform(_ key: RowListKey, in rows: Rows) {
    itemList?.perform(key.action)
  }

  func keyDidRelease() {}

  func click(_ row: Int, in rows: Rows) {
    guard let id = rows.rows?.id(at: row) else { return }
    itemList?.commit(id)
  }

  func doubleClick(_ row: Int, in rows: Rows) {}

  func press(_ row: Int, control: Int, in rows: Rows) -> RowListAnchor<AnyHashable>? {
    guard let id = rows.rows?.id(at: row) else { return nil }
    itemList?.press(id)
    return nil
  }

  func select(_ row: Int, in rows: Rows) {
    guard let id = rows.rows?.id(at: row) else { return }
    itemList?.select(id)
  }

  func menu(for row: Int, in rows: Rows) -> RowListMenu<Rows>? {
    guard let id = rows.rows?.id(at: row), let menu = itemList?.menu(for: id) else { return nil }
    return RowListMenu(menu: menu) { $0.rows?.index(of: id) }
  }
}
