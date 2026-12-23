import AppKit

/// PR のパネルの変更ファイルの列の源——`PrPanel` の行の組を行の列（`RowList`）へ渡し、列の操作をパネルの操作へ届ける。行の
/// 確認済みは、描くたびに PR ごとの状態から読む。「概要」の行はツリーの行の高さに下の空きを足した高さ、ほかの行はツリーの
/// 行の高さ。
///
/// キーと焦点はソース管理の変更の列と同じ型: ↑↓ は「概要」・フォルダ・ファイル行を渡って、ファイル行なら PR の diff を、
/// 「概要」なら概要を本体に出し（押している間は出さず、離したら出す）、← → はフォルダの開閉と親・子への移動、Enter は
/// ファイル行を開いて本文へ（フォルダは開閉、「概要」は概要を出す）、Esc は選択を外す。ファイル行のシングルクリックは選んで
/// 開き、ダブルクリックは開いて本文へ。フォルダのクリックは開閉。
final class PrListSource: RowListSource {
  let panel: PrPanel
  /// 行の文言の言語（列を載せる view が環境から写す）。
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

  /// ファイルの行だけに出す。
  func menu(for row: Int, in layout: PrLayout) -> RowListMenu<PrLayout>? {
    guard case .file(let path, _, _) = layout.items[row] else { return nil }
    let state = panel.state
    return panel.fileMenu(path).map {
      RowListMenu(menu: $0) { [panel] in
        panel.state === state ? $0.index[.file(path)] : nil
      }
    }
  }

  // MARK: - 行の中身

  /// 行 `item` を描くのに要る、行の組の外の事実（確認済みの数・ツリーで見せているか・ファイルのコメントの数）。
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
