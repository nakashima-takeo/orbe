import Foundation
import OrbeEditorCore

/// 面が、相手の面と行を揃えるために作る空き——文書の行の高さのうち段の数を超える分（字の無い段）と、
/// 相手と同じ高さの空きの塊。表示の構成が当てる行の型の地（→ `SurfacePresentation.gapStyle`）で塗る。行の型の地と行の
/// 上書きの地は、字の段にだけ出る。印を出せる行の頭の線は、字の無い段にも通す。
extension FrameBuilder {
  /// 見えている文書の行の区間の列 `visible` の、字の無い段に、空きの地と頭の線を置く（字の段が画面の外にある行にも置く）。
  /// 字の無い段を持つ項目が無い並び（相手を持たない面）では、何もしない。
  func drawBlankSegments(_ visible: [ClosedRange<Int>], _ source: Source, _ c: Context) {
    let g = c.g
    guard g.rows.hasBlankSegments else { return }
    let range = source.material.leadingMark?.range
    for row in visible.joined() {
      let blank = g.rows.blankSegments(ofLine: row)
      guard blank > 0 else { continue }
      let segments = g.rows.segments(ofLine: row)
      let top = g.segmentTop(row, segments)
      let bottom = g.segmentTop(row, segments + blank)
      let span = g.rows.lineSpan(ofLine: row)
      let style = c.palette.lineStyle(span?.style)
      if let underlay = style?.underlay {
        drawLineBackground(.color(underlay), top: top, bottom: bottom, c)
      }
      drawLineBackground(c.palette.gap, top: top, bottom: bottom, c)
      if let bar = style?.leadingBar { drawLeadingBar(bar, top: top, bottom: bottom, c) }
      guard let span, span.markGroup != nil else { continue }
      let override = lineOverride(
        span.override, row: .document(row), group: span.markGroup, range: range, c)
      drawMarkLine(override?.mark, top: top, bottom: bottom, c)
    }
  }

  /// 相手と同じ高さの空きの塊 `index` に、空きの地を置く。
  func drawGap(block index: Int, _ c: Context) {
    let g = c.g
    let top = g.blockTop(index)
    let end = g.rows.top(ofBlock: index, scale: g.scale) + g.rows.heights[index] * g.scale
    let bottom = g.top + end.rounded() - g.scrollY
    if bottom > top { drawLineBackground(c.palette.gap, top: top, bottom: bottom, c) }
  }
}
