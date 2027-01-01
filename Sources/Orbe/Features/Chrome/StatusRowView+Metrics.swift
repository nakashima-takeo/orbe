import SwiftUI

extension StatusRowView {
  func tabWidths(_ strip: TabStrip, in row: StatusTabLayout.Row) -> [CGFloat] {
    let fixed = strip.segments.flatMap { segment in
      segment.cells.map {
        fixedWidth(hasGlyph: $0.glyph != nil, hasMark: trailingMark(of: $0, in: segment) != nil)
      }
    }
    var widths = StatusTabLayout.widths(
      zip(strip.cells, fixed).map { cell, fixed in
        StatusTabLayout.CellSize(
          natural: textWidth(displayTitle(cell)) + fixed, floor: max(fixed, Chrome.tabMinWidth))
      }, in: row)
    if let e = model.editingIndex, widths.indices.contains(e) {
      widths[e] = min(
        Chrome.tabMaxWidth, max(textWidth(editingMeasureText()) + fixed[e], Chrome.tabEditFloor))
    }
    return widths
  }

  func displayTitle(_ cell: TabStrip.Cell) -> String {
    cell.title.isEmpty ? TabTitle.fallback : cell.title
  }

  func trailingMark(of cell: TabStrip.Cell, in segment: TabStrip.Segment) -> MarkGlyphKind? {
    if !cell.queuedInstructions.isEmpty { return .returnKey }
    return segment.isJob ? .job : nil
  }

  func homeCellWidth(_ name: String) -> CGFloat {
    let natural =
      textWidth(name) + Theme.Layout.homeCellGlyph + Theme.Space.note
      + Theme.Layout.homeCellPadX * 2
    return min(max(natural, Chrome.tabMinWidth), Chrome.tabMaxWidth)
  }

  func editingMeasureText() -> String {
    model.editingText.isEmpty ? model.editingPlaceholder : model.editingText
  }

  static let worktreeButtonLabel = "worktree"
  static let worktreeGlyphSize: CGFloat = 11
  static let worktreeButtonSpacing: CGFloat = 5

  func worktreeButtonWidth() -> CGFloat {
    let textW = fontResolver.width(Self.worktreeButtonLabel, base: Theme.Typography.chrome)
    return ceil(textW) + Self.worktreeGlyphSize + Self.worktreeButtonSpacing
      + (Theme.Space.step + Theme.Stroke.hairline) * 2
  }

  private func textWidth(_ text: String) -> CGFloat {
    ceil(fontResolver.width(text, base: fontResolver.tabTitleFont))
  }

  private func fixedWidth(hasGlyph: Bool, hasMark: Bool) -> CGFloat {
    let glyph = hasGlyph ? DSTab.glyphSize + Theme.Space.note : 0
    let mark = hasMark ? DSTab.trailingMarkSize + Theme.Space.note : 0
    return Theme.Space.step * 2 + glyph + mark
  }
}
