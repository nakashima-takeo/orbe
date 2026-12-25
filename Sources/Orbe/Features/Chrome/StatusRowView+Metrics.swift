import SwiftUI

extension StatusRowView {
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

  func naturalWidth(of cell: TabStrip.Cell) -> CGFloat {
    naturalWidth(text: displayTitle(cell), hasGlyph: cell.glyph != nil)
  }

  func homeCellWidth(_ name: String) -> CGFloat {
    let textW = fontResolver.width(name, base: fontResolver.tabTitleFont)
    let natural =
      ceil(textW) + Theme.Layout.homeCellGlyph + Theme.Space.note + Theme.Layout.homeCellPadX * 2
    return min(max(natural, Chrome.tabMinWidth), Chrome.tabMaxWidth)
  }

  func editingMeasureText() -> String {
    model.editingText.isEmpty ? model.editingPlaceholder : model.editingText
  }

  func editingNaturalWidth(hasGlyph: Bool) -> CGFloat {
    naturalWidth(text: editingMeasureText(), hasGlyph: hasGlyph)
  }

  static let worktreeButtonLabel = "worktree"
  static let worktreeGlyphSize: CGFloat = 11
  static let worktreeButtonSpacing: CGFloat = 5

  func worktreeButtonWidth() -> CGFloat {
    let textW = fontResolver.width(Self.worktreeButtonLabel, base: Theme.Typography.chrome)
    return ceil(textW) + Self.worktreeGlyphSize + Self.worktreeButtonSpacing
      + (Theme.Space.step + Theme.Stroke.hairline) * 2
  }

  private func naturalWidth(text: String, hasGlyph: Bool) -> CGFloat {
    let textW = fontResolver.width(text, base: fontResolver.tabTitleFont)
    let indicatorW: CGFloat = hasGlyph ? 12 + Theme.Space.note : 0
    return ceil(textW) + indicatorW + Theme.Space.step * 2
  }
}
