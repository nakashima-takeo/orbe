import AppKit

final class SearchResultsSource: RowListSource {
  let search: ProjectSearch

  init(search: ProjectSearch) {
    self.search = search
  }

  var rows: ProjectSearch { search }

  func rowCount(in search: ProjectSearch) -> Int { search.rowCount }

  func makeRowView() -> SearchResultRowView { SearchResultRowView(frame: .zero) }

  func show(_ row: Int, of search: ProjectSearch, in view: SearchResultRowView, emoji: NSFont?) {
    view.show(search.row(at: row), emoji: emoji)
  }

  func row(of selection: ProjectSearch.RowID, in search: ProjectSearch) -> Int? {
    search.rowIndex(of: selection)
  }

  func prepareRows(for appearance: NSAppearance) {
    SearchResultRowView.prepare(for: appearance)
  }

  var wantsFocus: Bool { search.focusRequest == .results }

  func focusRequestDidApply() { search.focusRequestDidApply() }

  func focusDidChange(_ focused: Bool) { search.focusDidChange(.results, focused: focused) }

  func perform(_ key: RowListKey, in search: ProjectSearch) {
    switch key.action {
    case .up: search.moveSelection(by: -1, isRepeat: key.isRepeat)
    case .down: search.moveSelection(by: 1, isRepeat: key.isRepeat)
    case .left: search.moveLeft()
    case .right: search.moveRight(isRepeat: key.isRepeat)
    case .enter: search.activateSelection()
    case .escape: search.dismiss(isRepeat: key.isRepeat)
    }
  }

  func keyDidRelease() { search.navigation.keyDidRelease() }

  func click(_ row: Int, in search: ProjectSearch) { search.click(search.row(at: row).id) }

  func doubleClick(_ row: Int, in search: ProjectSearch) {
    search.doubleClick(search.row(at: row).id)
  }

  func select(_ row: Int, in search: ProjectSearch) { search.select(search.row(at: row).id) }

  func menu(for row: Int, in search: ProjectSearch) -> RowListMenu<ProjectSearch>? {
    let target = search.row(at: row)
    return search.menu(target).map { RowListMenu(menu: $0) { $0.rowIndex(of: target) } }
  }
}
