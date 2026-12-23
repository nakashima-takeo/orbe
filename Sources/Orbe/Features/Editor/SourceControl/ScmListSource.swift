import AppKit

/// 変更の列の源——`ScmPanel` の変更の行の組（区分の見出し・ファイルの行・注記の行）を行の列（`RowList`）へ渡し、列の操作を
/// パネルの操作へ届ける。行の高さは種類ごとに違い、寸法は行の組と一緒に裏で作る（→ `ScmLayout.height`）。
///
/// キーと焦点は検索結果と同じ型: ↑↓ は区分の見出しとファイルの行を渡って（注記の行は飛ばす）その行を開き（押している間は
/// 開かず、離したら開く）、← はファイルの行から区分の見出しへ、→ は見出しから最初のファイルの行へ、Enter は選んでいる行を
/// 開いて本文へ、Esc は選択を外す。シングルクリックは選んで開き（焦点は列に残る）、ダブルクリックは開いて本文へ。行の中の
/// ボタンは行のクリックにならない。行・キー・押下は、列が描いている組で解く（パネルの組が差し替わってから列が読み直すまでの
/// 間に押しても、見えている行に当たる）。
final class ScmListSource: RowListSource {
  let panel: ScmPanel
  /// 行の文言の言語（列を載せる view が環境から写す）。
  var language = Language.systemDefault

  init(panel: ScmPanel) {
    self.panel = panel
  }

  /// 組はパネルの今の変更の行の組（差し替えるたびに新しい値）。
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
