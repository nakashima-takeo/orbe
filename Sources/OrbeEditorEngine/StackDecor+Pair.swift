import Metal
import OrbeEditorCore

/// 並列区画（`.pair`）の中央境・中央操作ガター・跨ぎ畳み帯・跨ぎ飾り帯・リサイズ強調線の描画。
extension StackDecor {
  /// 1) 境の線（`.line`）または中央操作ガター（`.gutter`）→ 2) 並列跨ぎ `FoldBand`・`RowBand` →
  /// 3) リサイズ強調線（`.line` は全高、`.gutter` は `holes` 差し引き左右 1px）の順で積む。
  func drawDividersAndBands(
    _ frame: Renderer.StackFrame, palette: StackPalette, _ t: Target
  ) {
    let split = frame.material.split
    let overlays = collectPairOverlays(frame, t)
    let allHoles = overlays.flatMap(\.holes).sorted { $0.lowerBound < $1.lowerBound }
    switch frame.material.dividerStyle {
    case .line:
      if allHoles.isEmpty {
        for range in frame.dividers {
          fill(x: split.left..<split.right, y: range, palette.divider.packed, t)
        }
      } else {
        for range in frame.dividers {
          fillDivider(
            x: split.left..<split.right, y: range, excluding: allHoles, palette.divider.packed, t)
        }
      }
    case .gutter:
      for entry in overlays {
        drawPairGutter(entry, split: split, scrollY: frame.scroll.position.y, palette: palette, t)
      }
    }
    for entry in overlays where !entry.foldBands.isEmpty || !entry.rowBands.isEmpty {
      drawPairBands(entry, t)
    }
    if let highlight = palette.highlight, frame.material.dividerHighlighted {
      switch frame.material.dividerStyle {
      case .line:
        let center = (split.left + split.right) / 2
        for range in frame.dividers {
          fill(
            x: (center - highlight.width / 2)..<(center + highlight.width / 2), y: range,
            highlight.color.packed, t)
        }
      case .gutter:
        let width = min(highlight.width, (split.right - split.left) / 2)
        for range in frame.dividers {
          fillDivider(
            x: split.left..<(split.left + width), y: range, excluding: allHoles,
            highlight.color.packed, t)
          fillDivider(
            x: (split.right - width)..<split.right, y: range, excluding: allHoles,
            highlight.color.packed, t)
        }
      }
    }
  }

  /// 境の線（view の pt）から、帯の縦区間 `excluding`（px・昇順）だけを差し引いて描く。
  private func fillDivider(
    x: Range<Double>, y: Range<Double>, excluding holes: [Range<Double>], _ color: UInt32,
    _ t: Target
  ) {
    let s = t.scale
    let x0 = (x.lowerBound * s).rounded()
    let x1 = max(x0 + 1, (x.upperBound * s).rounded())
    let y0 = (y.lowerBound * s).rounded()
    let y1 = (y.upperBound * s).rounded()
    guard y1 > y0 else { return }
    var piece = Piece(clip: MTLScissorRect(x: 0, y: 0, width: Int(t.width), height: Int(t.height)))
    var cursor = y0
    for hole in holes {
      if hole.upperBound <= cursor { continue }
      if hole.lowerBound >= y1 { break }
      if hole.lowerBound > cursor {
        piece.layers.shapes.append(
          ShapeInstance(
            rect: SIMD4(Float(x0), Float(cursor), Float(x1 - x0), Float(hole.lowerBound - cursor)),
            color: color, radius: 0, kind: 0))
      }
      cursor = max(cursor, hole.upperBound)
    }
    if cursor < y1 {
      piece.layers.shapes.append(
        ShapeInstance(
          rect: SIMD4(Float(x0), Float(cursor), Float(x1 - x0), Float(y1 - cursor)), color: color,
          radius: 0, kind: 0))
    }
    if !piece.layers.shapes.isEmpty { pieces.append(piece) }
  }

  private struct FoldItem {
    let index: Int
    let topPx: Double
    let lineCount: Int
  }

  private struct RowBandItem {
    let band: Int
    let topPx: Double
    let bottomPx: Double
  }

  /// 見えている並列区画 1 つ分の跨ぎ帯と中央操作ガターの材料。
  private struct VisiblePairOverlay {
    let section: Renderer.StackedPairOverlay
    let palette: FramePalette
    let bandClip: MTLScissorRect
    let gutterClip: MTLScissorRect
    let foldBands: [FoldItem]
    let rowBands: [RowBandItem]
    let holes: [Range<Double>]
  }

  private struct OverlayMetrics {
    let top: Double
    let scrollY: Double
    let contentY: Range<Double>
    let clipY: Range<Double>
    let scale: Double
  }

  private func collectPairOverlays(
    _ frame: Renderer.StackFrame, _ t: Target
  ) -> [VisiblePairOverlay] {
    guard !frame.pairOverlays.isEmpty else { return [] }
    let s = t.scale
    let split = frame.material.split
    var result: [VisiblePairOverlay] = []
    for section in frame.pairOverlays {
      let material = section.material
      guard let palette = material.palette else { continue }
      let bandClip = Self.scissor(x: 0..<(section.pairWidth * s).rounded(), y: section.clip, t)
      let gutterClip = Self.scissor(
        x: (split.left * s).rounded()..<(split.right * s).rounded(), y: section.clip, t)
      guard bandClip.width > 0, bandClip.height > 0 else { continue }
      let clipY = Double(bandClip.y)..<Double(bandClip.y + bandClip.height)
      let scrollY = ((frame.scroll.position.y - section.top) * s).rounded()
      let top = (Double(material.arrangement.placing.inset) * s).rounded()
      let from = max(0, clipY.lowerBound - top + scrollY - 1)
      let to = max(from, clipY.upperBound - top + scrollY + 1)
      let metrics = OverlayMetrics(
        top: top, scrollY: scrollY, contentY: from..<to, clipY: clipY, scale: s)
      var holes: [Range<Double>] = []
      let foldBands =
        to > from ? collectFoldBands(material, palette: palette, metrics, holes: &holes) : []
      let rowBands =
        to > from ? collectRowBands(material, palette: palette, metrics, holes: &holes) : []
      holes.sort { $0.lowerBound < $1.lowerBound }
      result.append(
        VisiblePairOverlay(
          section: section, palette: palette, bandClip: bandClip, gutterClip: gutterClip,
          foldBands: foldBands, rowBands: rowBands, holes: holes))
    }
    return result
  }

  private func collectFoldBands(
    _ material: FrameMaterial, palette: FramePalette, _ m: OverlayMetrics,
    holes: inout [Range<Double>]
  ) -> [FoldItem] {
    let rows = material.rows
    guard rows.hasBands, let band = material.arrangement.foldBand, palette.foldBand != nil else {
      return []
    }
    let heightPx = Double(band.height) * m.scale
    var items: [FoldItem] = []
    for index in rows.bands(from: m.contentY.lowerBound, to: m.contentY.upperBound, scale: m.scale)
    where rows.hasBand(index) {
      let topPx = m.top + rows.top(ofBand: index, scale: m.scale).rounded() - m.scrollY
      let bottomPx = (topPx + heightPx).rounded()
      guard bottomPx > m.clipY.lowerBound, topPx < m.clipY.upperBound else { continue }
      items.append(FoldItem(index: index, topPx: topPx, lineCount: rows.fold(index).count))
      holes.append(max(topPx, m.clipY.lowerBound)..<min(bottomPx, m.clipY.upperBound))
    }
    return items
  }

  private func collectRowBands(
    _ material: FrameMaterial, palette: FramePalette, _ m: OverlayMetrics,
    holes: inout [Range<Double>]
  ) -> [RowBandItem] {
    let rows = material.rows
    guard rows.hasRowBands, !material.arrangement.rowBands.isEmpty else { return [] }
    var items: [RowBandItem] = []
    for index in rows.blocks(from: m.contentY.lowerBound, to: m.contentY.upperBound, scale: m.scale)
    {
      guard case .rowBand(let band) = rows.contents[index],
        material.arrangement.rowBands.indices.contains(band),
        palette.rowBands.indices.contains(band)
      else { continue }
      let start = rows.top(ofBlock: index, scale: m.scale)
      let topPx = m.top + start.rounded() - m.scrollY
      let bottomPx = m.top + (start + rows.heights[index] * m.scale).rounded() - m.scrollY
      guard bottomPx > m.clipY.lowerBound, topPx < m.clipY.upperBound else { continue }
      items.append(RowBandItem(band: band, topPx: topPx, bottomPx: bottomPx))
      holes.append(max(topPx, m.clipY.lowerBound)..<min(bottomPx, m.clipY.upperBound))
    }
    return items
  }

  /// 並列区画の中央操作ガターを描く（背景塗り・罫線の切れ端を先に積み、ボタン箱・アイコンの切れ端を上に積む）。
  private func drawPairGutter(
    _ entry: VisiblePairOverlay, split: (left: Double, right: Double), scrollY: Double,
    palette: StackPalette, _ t: Target
  ) {
    guard entry.gutterClip.width > 0, entry.gutterClip.height > 0 else { return }
    let material = entry.section.material
    let s = t.scale
    guard let gutter = material.arrangement.actionGutter, let ink = entry.palette.actionGutter
    else {
      let range = entry.section.clip.lowerBound..<entry.section.clip.upperBound
      let width = min(1.0, (split.right - split.left) / 2)
      fillDivider(
        x: split.left..<(split.left + width), y: range, excluding: entry.holes,
        palette.divider.packed, t)
      fillDivider(
        x: (split.right - width)..<split.right, y: range, excluding: entry.holes,
        palette.divider.packed, t)
      return
    }
    var bgPiece = Piece(clip: entry.gutterClip)
    var buttonPiece = Piece(clip: entry.gutterClip)
    let clipTop = Double(entry.gutterClip.y)
    let clipBottom = Double(entry.gutterClip.y + entry.gutterClip.height)
    ActionGutterPainter(
      spec: ActionGutterPainter.Spec(
        gutter: gutter, ink: ink, icons: material.gutterButtonIcons,
        hoveredButton: material.gutterButtonHover),
      layout: ActionGutterPainter.Layout(
        rows: material.rows, lineCount: material.content?.text.lineCount ?? 0,
        lineHeight: entry.section.config.lineHeight,
        originXPt: split.left, widthPt: split.right - split.left,
        drawsLeftBorder: true, drawsRightBorder: true,
        topPx: (Double(material.arrangement.placing.inset) * s).rounded(),
        scrollYPx: ((scrollY - entry.section.top) * s).rounded(),
        clipY: clipTop..<clipBottom, holes: entry.holes, scale: s),
      images: t.images
    ).paint(
      backgrounds: &bgPiece.layers.shapes, boxes: &buttonPiece.layers.boxes,
      glyphs: &buttonPiece.layers.images)
    if !bgPiece.layers.shapes.isEmpty { pieces.append(bgPiece) }
    if !buttonPiece.layers.boxes.isEmpty
      || buttonPiece.layers.images.contains(where: { !$0.isEmpty })
    {
      pieces.append(buttonPiece)
    }
  }

  /// 並列区画の可視な跨ぎ畳み帯・飾り帯をそれぞれ `FoldBandPainter`・`RowBandPainter` で描く。
  private func drawPairBands(_ entry: VisiblePairOverlay, _ t: Target) {
    let material = entry.section.material
    let clipTop = Double(entry.bandClip.y)
    let clipBottom = Double(entry.bandClip.y + entry.bandClip.height)
    var piece = Piece(clip: entry.bandClip)
    if let band = material.arrangement.foldBand, let ink = entry.palette.foldBand,
      !entry.foldBands.isEmpty
    {
      let context = FoldBandPainter.Context(
        scale: t.scale, visibleY: clipTop..<clipBottom, atlas: t.atlas, fonts: t.fonts,
        resources: t.resources)
      for item in entry.foldBands {
        FoldBandPainter(
          spec: FoldBandPainter.Spec(
            band: band, ink: ink, icons: material.foldBandIcons, lineCount: item.lineCount,
            hovered: material.foldHover == item.index),
          rect: FoldBandPainter.Rect(topPx: item.topPx, widthPt: entry.section.pairWidth),
          context: context
        ).paint(into: &piece.layers)
      }
    }
    if !entry.rowBands.isEmpty {
      let context = RowBandPainter.Context(
        scale: t.scale, visibleY: clipTop..<clipBottom, atlas: t.atlas, fonts: t.fonts,
        resources: t.resources)
      for item in entry.rowBands {
        let icon =
          material.rowBandIcons.indices.contains(item.band) ? material.rowBandIcons[item.band] : nil
        RowBandPainter(
          spec: RowBandPainter.Spec(
            band: material.arrangement.rowBands[item.band], ink: entry.palette.rowBands[item.band],
            icon: icon),
          rect: RowBandPainter.Rect(
            topPx: item.topPx, bottomPx: item.bottomPx, widthPt: entry.section.pairWidth),
          context: context
        ).paint(into: &piece.layers)
      }
    }
    pieces.append(piece)
  }
}
