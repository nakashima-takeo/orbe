import AppKit
import OrbeEditorCore

/// 操作ガター（`ActionGutter`）を描く共通構造——単一面（`FrameBuilder`）と並列（`StackDecor`）の
/// 両方が共有し、塗り・左右 1px 罫線・2 スロット固定幾何のボタンを同じ式で積む。
struct ActionGutterPainter {
  struct Spec {
    let gutter: ActionGutterArrangement
    let ink: ActionGutterInk
    let icons: [ActionGutterButtonIcons]
    let hoveredButton: Int?
  }

  struct Layout {
    let rows: RowLayout
    let lineCount: Int
    let lineHeight: CGFloat
    let originXPt: Double
    let widthPt: Double
    let drawsLeftBorder: Bool
    let drawsRightBorder: Bool
    let topPx: Double
    let scrollYPx: Double
    let clipY: Range<Double>
    let holes: [Range<Double>]
    let scale: Double
  }

  private struct Metrics {
    let leftPx: Double
    let rightPx: Double
    let linePx: Double
    let contentY: Range<Double>
  }

  private struct Canvas {
    var backgrounds: [ShapeInstance]
    var boxes: [BoxInstance]
    var glyphs: [[GlyphInstance]]
    var fillRanges: [Range<Double>] = []
  }

  let spec: Spec
  let layout: Layout
  let images: ImageAtlas

  /// 背景塗り・罫線・ボタン箱・ボタンアイコンをそれぞれの層へ積む。
  func paint(
    backgrounds: inout [ShapeInstance], boxes: inout [BoxInstance],
    glyphs: inout [[GlyphInstance]]
  ) {
    let s = layout.scale
    let leftPx = (layout.originXPt * s).rounded()
    let rightPx = ((layout.originXPt + layout.widthPt) * s).rounded()
    guard rightPx > leftPx, layout.clipY.upperBound > layout.clipY.lowerBound else { return }
    let linePx = max(1.0, (1.0 * s).rounded())
    let from = max(0, layout.clipY.lowerBound - layout.topPx + layout.scrollYPx - 1)
    let to = layout.clipY.upperBound - layout.topPx + layout.scrollYPx + 1
    let metrics = Metrics(leftPx: leftPx, rightPx: rightPx, linePx: linePx, contentY: from..<to)
    var canvas = Canvas(backgrounds: backgrounds, boxes: boxes, glyphs: glyphs)
    paintInserted(metrics, into: &canvas)
    paintDocuments(metrics, into: &canvas)
    let excluded = (layout.holes + canvas.fillRanges).sorted { $0.lowerBound < $1.lowerBound }
    if layout.drawsLeftBorder {
      appendBorder(
        x: leftPx..<leftPx + linePx, excluding: excluded, color: spec.ink.line.packed,
        into: &canvas.backgrounds)
    }
    if layout.drawsRightBorder {
      appendBorder(
        x: (rightPx - linePx)..<rightPx, excluding: excluded, color: spec.ink.line.packed,
        into: &canvas.backgrounds)
    }
    backgrounds = canvas.backgrounds
    boxes = canvas.boxes
    glyphs = canvas.glyphs
  }

  private func paintInserted(_ m: Metrics, into canvas: inout Canvas) {
    let s = layout.scale
    let rows = layout.rows
    let lineHeightPx = Double(layout.lineHeight) * s
    for block in rows.blocks(from: m.contentY.lowerBound, to: m.contentY.upperBound, scale: s) {
      guard case .lines(let lines) = rows.contents[block], !lines.isEmpty else { continue }
      let blockStart = rows.top(ofBlock: block, scale: s)
      let first = rows.inserted(atY: m.contentY.lowerBound, block: block, scale: s).line
      for offset in first..<lines.count {
        let rowTop =
          layout.topPx
          + (blockStart + Double(rows.insertedHeight(before: offset, inBlock: block)) * lineHeightPx)
          .rounded() - layout.scrollYPx
        if rowTop >= layout.clipY.upperBound { break }
        let rowEnd =
          layout.topPx
          + (blockStart
          + Double(rows.insertedHeight(before: offset + 1, inBlock: block)) * lineHeightPx)
          .rounded() - layout.scrollYPx
        guard rowEnd > layout.clipY.lowerBound else { continue }
        let inserted = lines[offset]
        if let fill = inserted.gutterFill { paintFill(fill, y: rowTop..<rowEnd, m, into: &canvas) }
        if let buttons = inserted.gutterButtons {
          paintButtons(buttons, firstSegmentTopPx: rowTop, into: &canvas)
        }
      }
    }
  }

  private func paintDocuments(_ m: Metrics, into canvas: inout Canvas) {
    let s = layout.scale
    let rows = layout.rows
    guard
      let visible = rows.lines(
        from: m.contentY.lowerBound, to: m.contentY.upperBound, lineCount: layout.lineCount,
        scale: s)
    else { return }
    for run in rows.visibleRuns(in: visible) {
      for row in run {
        guard let span = rows.lineSpan(ofLine: row) else { continue }
        let hasFill = span.gutterFill != nil
        let hasButtons = span.line == row && span.gutterButtons != nil
        guard hasFill || hasButtons else { continue }
        let rowTop = layout.topPx + rows.y(ofLine: row, scale: s).rounded() - layout.scrollYPx
        let height = rows.height(ofLine: row)
        let rowEnd =
          layout.topPx + rows.y(ofSegment: height, line: row, scale: s).rounded() - layout.scrollYPx
        guard rowEnd > layout.clipY.lowerBound, rowTop < layout.clipY.upperBound else { continue }
        if let fill = span.gutterFill { paintFill(fill, y: rowTop..<rowEnd, m, into: &canvas) }
        if hasButtons, let buttons = span.gutterButtons {
          paintButtons(buttons, firstSegmentTopPx: rowTop, into: &canvas)
        }
      }
    }
  }

  private func paintFill(
    _ index: Int, y: Range<Double>, _ m: Metrics, into canvas: inout Canvas
  ) {
    guard spec.ink.fills.indices.contains(index) else { return }
    let y0 = max(y.lowerBound, layout.clipY.lowerBound)
    let y1 = min(y.upperBound, layout.clipY.upperBound)
    guard y1 > y0 else { return }
    let fill = spec.ink.fills[index]
    let height = Float(y1 - y0)
    canvas.backgrounds.append(
      ShapeInstance(
        rect: SIMD4(Float(m.leftPx), Float(y0), Float(m.rightPx - m.leftPx), height),
        color: fill.background.packed, radius: 0, kind: 0))
    if layout.drawsLeftBorder {
      canvas.backgrounds.append(
        ShapeInstance(
          rect: SIMD4(Float(m.leftPx), Float(y0), Float(m.linePx), height),
          color: fill.line.packed, radius: 0, kind: 0))
    }
    if layout.drawsRightBorder {
      canvas.backgrounds.append(
        ShapeInstance(
          rect: SIMD4(Float(m.rightPx - m.linePx), Float(y0), Float(m.linePx), height),
          color: fill.line.packed, radius: 0, kind: 0))
    }
    canvas.fillRanges.append(y0..<y1)
  }

  private func paintButtons(
    _ buttons: GutterButtons, firstSegmentTopPx: Double, into canvas: inout Canvas
  ) {
    let s = layout.scale
    let offsetY = Double(spec.gutter.buttonOffsetY(lineHeight: layout.lineHeight))
    let buttonTopPx = firstSegmentTopPx + (offsetY * s).rounded()
    let buttonHeightPx = (Double(spec.gutter.buttonSize.height) * s).rounded()
    guard buttonTopPx < layout.clipY.upperBound,
      buttonTopPx + buttonHeightPx > layout.clipY.lowerBound
    else { return }
    let y = buttonTopPx..<(buttonTopPx + buttonHeightPx)
    if let leading = buttons.leading {
      paintButton(
        leading, xPt: layout.originXPt + Double(spec.gutter.leadingX.lowerBound), y: y,
        into: &canvas)
    }
    if let trailing = buttons.trailing {
      paintButton(
        trailing, xPt: layout.originXPt + Double(spec.gutter.trailingX.lowerBound), y: y,
        into: &canvas)
    }
  }

  private func paintButton(
    _ button: GutterButton, xPt: Double, y: Range<Double>, into canvas: inout Canvas
  ) {
    guard spec.ink.buttons.indices.contains(button.style) else { return }
    let s = layout.scale
    let hovered = spec.hoveredButton == button.id
    let style = spec.ink.buttons[button.style]
    let fill = (hovered ? style.hoverBackground : style.background) ?? .clear
    let border = (hovered ? style.hoverBorder : style.border) ?? .clear
    let x0 = (xPt * s).rounded()
    let widthPx = ((xPt + Double(spec.gutter.buttonSize.width)) * s).rounded() - x0
    let heightPx = y.upperBound - y.lowerBound
    if fill != .clear || border != .clear {
      let rect = SIMD4<Float>(Float(x0), Float(y.lowerBound), Float(widthPx), Float(heightPx))
      let radius = Float(Double(spec.gutter.buttonRadius) * s)
      let strokeWidth: Float = border != .clear ? Float(max(1.0, (1.0 * s).rounded())) : 0
      canvas.boxes.append(
        BoxInstance(
          quad: rect, box: rect, radius: SIMD4(repeating: radius), strokeWidth: strokeWidth,
          sigma: 0, shadowOffset: 0, fill: fill.packed, stroke: border.packed, shadow: 0))
    }
    guard spec.icons.indices.contains(button.style) else { return }
    let iconSet = spec.icons[button.style]
    guard let pixels = hovered ? iconSet.hover : iconSet.normal,
      let entry = images.entry(pixels)
    else { return }
    let iconX = (x0 + (widthPx - Double(entry.width)) / 2).rounded()
    let iconY = (y.lowerBound + (heightPx - Double(entry.height)) / 2).rounded()
    FrameBuilder.append(
      GlyphInstance(
        position: SIMD2(Float(iconX), Float(iconY)),
        size: SIMD2(Float(entry.width), Float(entry.height)),
        uv: SIMD2(Float(entry.x), Float(entry.y)), color: 0xFFFF_FFFF),
      to: &canvas.glyphs, page: entry.page)
  }

  private func appendBorder(
    x: Range<Double>, excluding holes: [Range<Double>], color: UInt32,
    into shapes: inout [ShapeInstance]
  ) {
    let width = x.upperBound - x.lowerBound
    var cursor = layout.clipY.lowerBound
    for hole in holes {
      if hole.upperBound <= cursor { continue }
      if hole.lowerBound >= layout.clipY.upperBound { break }
      if hole.lowerBound > cursor {
        shapes.append(
          ShapeInstance(
            rect: SIMD4(
              Float(x.lowerBound), Float(cursor), Float(width), Float(hole.lowerBound - cursor)),
            color: color, radius: 0, kind: 0))
      }
      cursor = max(cursor, hole.upperBound)
    }
    if cursor < layout.clipY.upperBound {
      shapes.append(
        ShapeInstance(
          rect: SIMD4(
            Float(x.lowerBound), Float(cursor), Float(width),
            Float(layout.clipY.upperBound - cursor)
          ),
          color: color, radius: 0, kind: 0))
    }
  }
}
