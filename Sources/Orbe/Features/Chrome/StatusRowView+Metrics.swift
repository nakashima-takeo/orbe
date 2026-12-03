import SwiftUI

/// タブ行の寸法計算（幅・自然幅）。描画（`StatusRowView`）から分離する。入力は body が読んだ
/// `TabStrip` 1 つで、model の配列を index で引かない。
/// 幅計測の基底は常にタブタイトル実効フォント（描画 `DSTab` と同じ resolver）でズレを避ける。
extension StatusRowView {
  /// shrink 幅（純関数 `StatusTabLayout`）を出したうえで、編集タブの幅だけ編集用の下限で上書きする。
  /// 純関数のシグネチャは変えず、上書きは View 側に閉じる（溢れは横 ScrollView が吸収）。
  /// `strip.count` と同じ要素数。
  func tabWidths(
    _ strip: TabStrip, available: CGFloat, accessories: StatusTabLayout.Accessories
  ) -> [CGFloat] {
    var widths = StatusTabLayout.widths(
      naturals: strip.cells.map(naturalWidth(of:)), segments: strip.ranges, available: available,
      accessories: accessories)
    if let e = model.editingIndex, widths.indices.contains(e) {
      let glyph = strip.cells[e].glyph
      widths[e] = min(
        Chrome.tabMaxWidth, max(editingNaturalWidth(hasGlyph: glyph != nil), Chrome.tabEditFloor))
    }
    return widths
  }

  func displayTitle(_ cell: TabStrip.Cell) -> String {
    cell.title.isEmpty ? TabTitle.fallback : cell.title
  }

  /// タブの自然幅（タイトル＋状態グリフ＋左右余白）。shrink-to-fit の上限（cap は widths 側）。
  func naturalWidth(of cell: TabStrip.Cell) -> CGFloat {
    naturalWidth(text: displayTitle(cell), hasGlyph: cell.glyph != nil)
  }

  /// 編集タブの基底テキスト。入力があればそれ、空なら戻り先の派生名（field 幅とズレないように）。
  func editingMeasureText() -> String {
    model.editingText.isEmpty ? model.editingPlaceholder : model.editingText
  }

  /// 編集タブの自然幅（`editingText`／派生名を基底に測る。上書き前の cap 値）。
  func editingNaturalWidth(hasGlyph: Bool) -> CGFloat {
    naturalWidth(text: editingMeasureText(), hasGlyph: hasGlyph)
  }

  /// ボードのセルの幅（家のグリフ＋workspace 名。縮まない）。
  func boardCellWidth(_ label: String) -> CGFloat {
    min(Chrome.tabMaxWidth, max(Chrome.tabMinWidth, naturalWidth(text: label, hasGlyph: true)))
  }

  /// 行の末尾の `worktree` ボタンの文字（訳さない固定の ASCII）・線画の大きさ・線画と文字の間隔。
  static let worktreeButtonLabel = "worktree"
  static let worktreeGlyphSize: CGFloat = 11
  static let worktreeButtonSpacing: CGFloat = 5

  /// 行の末尾の `worktree` ボタンの幅（線画＋間隔＋文字の実測＋左右の余白 8 と枠 1）。縮まない。
  func worktreeButtonWidth() -> CGFloat {
    let textW = fontResolver.width(Self.worktreeButtonLabel, base: Theme.Typography.chrome)
    return ceil(textW) + Self.worktreeGlyphSize + Self.worktreeButtonSpacing
      + (Theme.Space.step + Theme.Stroke.hairline) * 2
  }

  /// タブ行の左端にボードのセルと区切りが取る幅。タブに配る利用可能幅から先に引く。
  func boardReserve(_ label: String?) -> CGFloat {
    label.map { boardCellWidth($0) + Chrome.tabGap * 2 + Theme.Stroke.hairline } ?? 0
  }

  /// 自然幅の共通式（タイトル＋状態グリフ＋左右余白）。基底は常にタブタイトル実効フォント（描画
  /// `DSTab` と同じ resolver）。インジケータ幅は DSTab の描画に揃える: グリフ 12pt＋gap 6、無しは 0。
  /// 左右 padding 8×2。通常タブと編集タブで唯一の寸法源とし、片方だけズレるのを防ぐ。
  private func naturalWidth(text: String, hasGlyph: Bool) -> CGFloat {
    let textW = fontResolver.width(text, base: fontResolver.tabTitleFont)
    let indicatorW: CGFloat = hasGlyph ? 12 + Theme.Space.note : 0
    return ceil(textW) + indicatorW + Theme.Space.step * 2
  }
}
