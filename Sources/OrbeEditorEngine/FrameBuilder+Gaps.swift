import Foundation
import OrbeEditorCore

extension FrameBuilder {
  func drawBlankSegments(_ visible: [ClosedRange<Int>], _ source: Source, _ c: Context) {
    let g = c.g
    guard g.rows.hasBlankSegments else { return }
    for row in visible.joined() {
      let blank = g.rows.blankSegments(ofLine: row)
      guard blank > 0 else { continue }
      let segments = g.rows.segments(ofLine: row)
      let top = g.segmentTop(row, segments)
      let bottom = g.segmentTop(row, segments + blank)
      let span = g.rows.lineSpan(ofLine: row)
      let style = c.palette.lineStyle(span?.style)
      if let underlay = style?.underlay {
        drawLineBackground(.color(underlay), fromX: 0, top: top, bottom: bottom, c)
      }
      drawLineBackground(c.palette.gap, top: top, bottom: bottom, c)
      if let bar = style?.leadingBar { drawLeadingBar(bar, top: top, bottom: bottom, c) }
      guard let span, span.markGroup != nil else { continue }
      let override = lineOverride(
        span.override, row: .document(row), groups: (span.markGroup, span.numberSelectGroup),
        source: source, c)
      drawMarkLine(override?.mark, top: top, bottom: bottom, c)
    }
  }

  func drawGap(block index: Int, _ c: Context) {
    let g = c.g
    let top = g.blockTop(index)
    let end = g.rows.top(ofBlock: index, scale: g.scale) + g.rows.heights[index] * g.scale
    let bottom = g.top + end.rounded() - g.scrollY
    if bottom > top { drawLineBackground(c.palette.gap, top: top, bottom: bottom, c) }
  }
}
