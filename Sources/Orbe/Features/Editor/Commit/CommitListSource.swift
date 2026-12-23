import AppKit

/// コミット一覧の列の源——`CommitTreeModel` の行の組を `RowList` へ渡し、列の操作をモデルへ届ける。
final class CommitListSource: RowListSource {
  let model: CommitTreeModel
  var language = Language.systemDefault
  var now: () -> Date = Date.init

  init(model: CommitTreeModel) {
    self.model = model
  }

  var rows: CommitListLayout { model.layout }

  func rowCount(in layout: CommitListLayout) -> Int { layout.items.count }

  func rowHeights(in layout: CommitListLayout) -> [CGFloat]? { layout.heights }

  func makeRowView() -> CommitRowView { CommitRowView(frame: .zero) }

  func show(_ row: Int, of layout: CommitListLayout, in view: CommitRowView, emoji: NSFont?) {
    view.show(layout.items[row], language: language, emoji: emoji, now: now())
  }

  func row(of selection: CommitRowID, in layout: CommitListLayout) -> Int? {
    layout.index[selection]
  }

  func prepareRows(for appearance: NSAppearance) {
    CommitRowView.prepare(for: appearance)
  }

  var wantsFocus: Bool { model.wantsFocus }

  func focusRequestDidApply() { model.focusRequestDidApply() }

  func focusDidChange(_ focused: Bool) { model.focusDidChange(focused) }

  func perform(_ key: RowListKey, in layout: CommitListLayout) {
    switch key.action {
    case .up: model.moveSelection(by: -1, isRepeat: key.isRepeat, in: layout)
    case .down: model.moveSelection(by: 1, isRepeat: key.isRepeat, in: layout)
    case .left: model.moveLeft(isRepeat: key.isRepeat)
    case .right: model.moveRight(isRepeat: key.isRepeat, in: layout)
    case .enter: model.activateSelection()
    case .escape: model.escape(isRepeat: key.isRepeat)
    }
  }

  func keyDidRelease() { model.navigation.keyDidRelease() }

  func click(_ row: Int, in layout: CommitListLayout) { model.click(row, in: layout) }

  func doubleClick(_ row: Int, in layout: CommitListLayout) { model.doubleClick(row, in: layout) }

  func select(_ row: Int, in layout: CommitListLayout) {
    if let id = layout.id(at: row) { model.select(id) }
  }

  func menu(for row: Int, in layout: CommitListLayout) -> RowListMenu<CommitListLayout>? {
    guard case .commit(let commit, _, _, _, _) = layout.items[row] else { return nil }
    return model.menu(commit).map {
      RowListMenu(menu: $0) { $0.index[.commit(oid: commit.oid)] }
    }
  }
}
