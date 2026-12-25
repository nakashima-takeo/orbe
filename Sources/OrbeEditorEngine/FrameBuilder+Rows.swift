import Foundation
import OrbeEditorCore

extension FrameBuilder {
  func drawRows(_ source: Source, _ content: SurfaceContent, cache: LineLayoutCache, _ c: Context) {
    let g = c.g
    let rows = g.rows
    let bottom = g.scrollY + g.height - g.top
    drawBands(source, c)
    drawRowBands(source, c)
    drawZones(source, c)
    drawLeadingMark(source, c)
    drawInsertedLines(
      rows.blocks(from: g.scrollY, to: bottom, scale: g.scale), source, cache: cache, c)
    if let visibleRows = rows.lines(
      from: g.scrollY, to: bottom, lineCount: content.text.lineCount, scale: g.scale)
    {
      let runs = rows.visibleRuns(in: visibleRows)
      drawBlankSegments(runs, source, c)
      let baseline = (Double(c.config.baseline) * g.scale).rounded()
      let numberFont = c.fonts.id(c.config.gutterFont)
      let laid = layRows(runs, source, text: content.text, cache: cache, c)
      var roles = content.roles.cursor(from: laid.first?.head ?? 0)
      var hovered: (row: Int, link: Range<Int>?)?
      for item in laid {
        let top = g.segmentTop(item.row, item.segment)
        let bottom = g.segmentTop(item.row, item.segment + 1)
        let span = rows.lineSpan(ofLine: item.row)
        let style = c.palette.lineStyle(span?.style)
        let rowKey = LeadingMarkRow.document(item.row)
        let override = lineOverride(
          span?.override, row: rowKey, groups: (span?.markGroup, span?.numberSelectGroup),
          source: source, c)
        drawLineGround(style, override: override, top: top, bottom: bottom, c)
        drawNumberBackground(
          override: override, row: (rowKey, span?.numberSelectGroup), y: top..<bottom,
          source: source, c)
        if span?.markGroup != nil { drawMarkLine(override?.mark, top: top, bottom: bottom, c) }
        if let style, item.segment == 0 {
          drawSign(style, baseline: top + baseline, cache: cache, source, c)
        }
        if c.linkPointer != nil, hovered?.row != item.row {
          hovered = (item.row, hoveredLink(in: laid, row: item.row, c))
        }
        drawSegment(item, link: hovered?.link, source, roles: &roles, c)
        guard item.segment == 0 else { continue }
        let numberInk = override?.numberColor
        if source.material.arrangement.numbersOwnLines {
          drawNumber(
            item.row + 1, rowTop: top, inset: c.gutter.ownInset, font: numberFont,
            ink: numberInk, c)
        }
        if c.gutter.other != nil, let other = rows.otherNumber(ofLine: item.row) {
          drawNumber(
            other, rowTop: top, inset: c.gutter.otherInset, font: numberFont, ink: numberInk, c)
        }
      }
      if c.gutter.marks > 0 {
        drawMarks(source.material.marks, rows: visibleRows, lineCount: content.text.lineCount, c)
      }
    } else {
      cache.endFrame()
    }
    drawActionGutter(source, lineCount: content.text.lineCount, c)
  }

  private func drawSegment(
    _ item: RowInFrame, link: Range<Int>?, _ source: Source, roles: inout RoleRuns.Cursor,
    _ c: Context
  ) {
    let top = c.g.segmentTop(item.row, item.segment)
    let line = c.indented(item.indent)
    let visible = visibleGlyphs(item.laid, line)
    drawCharacterShapes(item.characters, item.laid, rowTop: top, window: visible.offsets, line)
    drawWhitespace(item.laid, rowTop: top, window: visible.offsets, line)
    if let link { drawLinkUnderline(item, link: link, rowTop: top, window: visible.offsets, line) }
    overlays.draw(item.overlay, item.laid, rowTop: top, line.pen)
    drawHighlights(item, source.material.highlights, rowTop: top, window: visible.offsets, line)
    let place = SegmentPlace(start: item.start, top: top, characters: item.characters)
    let width = drawText(item.laid, at: place, visible, roles: &roles, line)
    if c.g.rows.wrapping == nil { longestLine = max(longestLine, width) }
  }

  func drawSign(
    _ style: LineInk, baseline: Double, cache: LineLayoutCache, _ source: Source, _ c: Context
  ) {
    guard let sign = style.sign, c.gutter.sign > 0 else { return }
    let g = c.g
    let laid = cache.line(
      LineShaper.source(sign), tabColumns: source.material.tabColumns, config: c.config,
      fonts: c.fonts)
    let left = g.column - Double(c.gutter.sign) * g.scale
    let x0 = (left + (Double(c.gutter.sign) - Double(laid.width)) / 2 * g.scale).rounded()
    for i in laid.glyphs.indices {
      let y = laid.ys.isEmpty ? baseline : baseline - Double(laid.ys[i]) * g.scale
      place(
        Glyph(
          font: laid.fonts[i], glyph: laid.glyphs[i], x: x0 + Double(laid.xs[i]) * g.scale,
          baseline: y), style.signInk, .gutter, c)
    }
  }

  private func drawInsertedLines(
    _ blocks: Range<Int>, _ source: Source, cache: LineLayoutCache, _ c: Context
  ) {
    let g = c.g
    for index in blocks {
      if case .gap = g.rows.contents[index] { drawGap(block: index, c) }
      guard case .lines(let lines) = g.rows.contents[index], !lines.isEmpty else { continue }
      let first = g.rows.inserted(atY: g.scrollY, block: index, scale: g.scale).line
      for offset in first..<lines.count {
        guard g.insertedTop(block: index, line: offset) < g.height else { break }
        drawInsertedLine(lines[offset], at: (index, offset), source, cache: cache, c)
      }
    }
  }

  private func drawInsertedLine(
    _ inserted: InsertedLine, at item: (block: Int, line: Int), _ source: Source,
    cache: LineLayoutCache, _ c: Context
  ) {
    let g = c.g
    let (block, line) = item
    let top = g.insertedTop(block: block, line: line)
    let bottom = g.insertedTop(
      block: block, line: line, segment: g.rows.segments(ofInserted: line, inBlock: block))
    let end = g.insertedTop(block: block, line: line + 1)
    guard end > g.top else { return }
    let style = c.palette.lineStyle(inserted.style)
    let group = inserted.line == nil ? nil : inserted.markGroup
    let numberGroup = inserted.line == nil ? nil : inserted.numberSelectGroup
    let rowKey = LeadingMarkRow.inserted(block: block, line: line)
    let override = lineOverride(
      inserted.override, row: rowKey, groups: (group, numberGroup), source: source, c)
    if let underlay = style?.underlay {
      drawLineBackground(.color(underlay), fromX: 0, top: top, bottom: end, c)
    }
    drawLineBackground(
      override?.background.map(LineFill.color) ?? style?.background, top: top, bottom: bottom, c)
    if let overlay = override?.overlay {
      drawLineBackground(.color(overlay), top: top, bottom: bottom, c)
    }
    drawNumberBackground(
      override: override, row: (rowKey, numberGroup), y: top..<bottom, source: source, c)
    if end > bottom { drawLineBackground(c.palette.gap, top: bottom, bottom: end, c) }
    if let bar = style?.leadingBar { drawLeadingBar(bar, top: top, bottom: end, c) }
    if group != nil { drawMarkLine(override?.mark, top: top, bottom: end, c) }
    let headVisible = top + g.lineHeight > g.top
    if let style, headVisible {
      let baseline = (Double(c.config.baseline) * g.scale).rounded()
      drawSign(style, baseline: top + baseline, cache: cache, source, c)
    }
    guard let row = inserted.line,
      source.material.rowSourceContents.indices.contains(inserted.source)
    else { return }
    let origin = source.material.rowSourceContents[inserted.source]
    guard row < origin.text.lineCount else { return }
    if c.gutter.other != nil, inserted.showsNumber, headVisible {
      let font = c.fonts.id(c.config.gutterFont)
      drawNumber(
        row + 1, rowTop: top, inset: c.gutter.otherInset, font: font, ink: override?.numberColor, c)
    }
    let text = InsertedText(
      row: row, source: inserted.source, origin: origin,
      characters: source.material.characters.spans(ofSource: inserted.source, line: row),
      inserted: insertedInk(
        g.rows.insertedCharacters.insertions(into: row, of: inserted.source), source))
    drawInsertedText(text, at: item, cache: cache, c)
  }

  private func insertedInk(_ insertions: LineInsertions?, _ source: Source) -> InsertedInk? {
    guard let insertions,
      source.material.rowSourceContents.indices.contains(insertions.source)
    else { return nil }
    let origin = source.material.rowSourceContents[insertions.source]
    return InsertedInk(
      spans: insertions.spans, roles: origin.roles, start: origin.text.lineStart(insertions.line))
  }

  private struct InsertedText {
    let row: Int
    let source: Int
    let origin: SurfaceContent
    let characters: ArraySlice<SurfaceCharacters.Span>
    let inserted: InsertedInk?
  }

  private func drawInsertedText(
    _ text: InsertedText, at item: (block: Int, line: Int), cache: LineLayoutCache, _ c: Context
  ) {
    let g = c.g
    let (lineSource, start) = g.rows.insertedCharacters.source(
      line: text.row, of: text.source, in: text.origin.text)
    let needsCarets = !text.characters.isEmpty || text.inserted != nil
    let characters = { (range: SegmentRange) in
      SegmentCharacters(
        spans: text.characters, inserted: text.inserted, range: range, map: lineSource.map)
    }
    guard let wrap = g.rows.wrap(ofInserted: item.line, inBlock: item.block) else {
      let top = g.insertedTop(block: item.block, line: item.line)
      guard top + g.lineHeight > g.top else { return }
      let laid = cache.line(
        lineSource, tabColumns: c.tabColumns, config: c.config, fonts: c.fonts,
        carets: needsCarets)
      let place = SegmentPlace(start: start, top: top, characters: characters(.whole))
      let width = drawInserted(laid, at: place, text.origin, c)
      if g.rows.wrapping == nil { longestLine = max(longestLine, width) }
      return
    }
    let (shown, decor) = cache.read(lineSource)
    for segment in 0..<wrap.segments {
      let top = g.insertedTop(block: item.block, line: item.line, segment: segment)
      if top >= g.height { break }
      guard top + g.lineHeight > g.top else { continue }
      let range = SegmentRange(segment, of: wrap)
      let units = range.units(in: shown)
      let piece = decor.segment(units)
      var laid = cache.line(
        shown.segment(units, last: range.end == nil), tabColumns: c.tabColumns, config: c.config,
        fonts: c.fonts, carets: needsCarets || piece.needsCarets)
      laid.decor = piece
      let place = SegmentPlace(start: start, top: top, characters: characters(range))
      _ = drawInserted(laid, at: place, text.origin, c.indented(segment > 0 ? wrap.indent : 0))
    }
  }

  private func drawInserted(
    _ laid: LaidOutLine, at place: SegmentPlace, _ origin: SurfaceContent, _ c: Context
  ) -> CGFloat {
    let visible = visibleGlyphs(laid, c)
    drawCharacterShapes(
      place.characters, laid, rowTop: place.top, window: visible.offsets, c)
    drawWhitespace(laid, rowTop: place.top, window: visible.offsets, c)
    var roles = origin.roles.cursor(from: place.start)
    return drawText(laid, at: place, visible, roles: &roles, c)
  }

  struct SegmentPlace {
    let start: Int
    let top: Double
    let characters: SegmentCharacters
  }

  func drawText(
    _ line: LaidOutLine, at segment: SegmentPlace, _ visible: VisibleGlyphs,
    roles: inout RoleRuns.Cursor, _ c: Context
  ) -> CGFloat {
    let g = c.g
    let characters = segment.characters
    let baseline = segment.top + c.pen.baseline
    let originX = c.originX
    if visible.offsets != nil {
      var run: Range<ShownOffset> = 0..<0
      var ink = c.palette.text
      for i in visible.glyphs {
        let offset = line.offsets[i]
        if !run.contains(offset) {
          let found = characters.run(at: offset, roles: &roles, start: segment.start)
          run = found.range
          ink = c.palette.ink(found.role, characters: found.style)
        }
        let x = originX + Double(line.xs[i]) * g.scale
        let y = line.ys.isEmpty ? baseline : baseline - Double(line.ys[i]) * g.scale
        let glyph = Glyph(font: line.fonts[i], glyph: line.glyphs[i], x: x, baseline: y)
        place(glyph, ink, .text, c)
      }
    }
    return drawOmittedMark(line, baseline: baseline, c)
  }

  func drawOmittedMark(_ line: LaidOutLine, baseline: Double, _ c: Context) -> CGFloat {
    guard let mark = line.omittedMark else { return line.width }
    let g = c.g
    let markX = c.originX + Double(line.width + c.config.cell) * g.scale
    for j in mark.glyphs.indices {
      let x = markX + Double(mark.xs[j]) * g.scale
      if x > g.textRight { break }
      place(
        Glyph(font: mark.fonts[j], glyph: mark.glyphs[j], x: x, baseline: baseline),
        c.palette.gutterText, .text, c)
    }
    return line.width + c.config.cell + mark.width
  }
}

extension FrameBuilder {
  struct RowInFrame {
    let row: Int
    let start: Int
    let end: Int
    let segment: Int
    let indent: Float
    let laid: LaidOutLine
    let overlay: SegmentOverlays
    let characters: SegmentCharacters

    var range: SegmentRange { characters.range }
    var map: ShownMap { characters.map }
    var head: Int { start + map.column(at: range.start) }
  }

  func layRows(
    _ runs: [ClosedRange<Int>], _ source: Source, text: TextRope, cache: LineLayoutCache,
    _ c: Context
  ) -> [RowInFrame] {
    var result: [RowInFrame] = []
    result.reserveCapacity(runs.reduce(0) { $0 + $1.count })
    var overlays = CaretOverlays(
      source.material.caret, drop: source.material.drop, caretVisible: source.caretVisible,
      text: text, from: text.lineStart(runs.first?.lowerBound ?? 0))
    let g = c.g
    let fonts = c.fonts
    let highlights = source.material.highlights
    let lastRow = text.lineCount - 1
    let tabColumns = source.material.tabColumns
    for rows in runs {
      let starts = text.lineStarts(rows.lowerBound..<(rows.upperBound + 1))
      for (index, row) in rows.enumerated() {
        let start = starts[index]
        let end = starts[index + 1]
        let overlay = overlays.next(row: row, line: start..<end)
        let characters = source.material.characters.spans(ofLine: row)
        let insertions = g.rows.insertedCharacters.insertions(into: row)
        let needsCarets =
          overlay.needsCarets || !characters.isEmpty || insertions != nil
          || highlights.touches(start..<max(end, start + 1))
        let wrap = g.rows.wrap(ofLine: row)
        let map = g.rows.map(ofLine: row)
        let inserted = insertedInk(insertions, source)
        var read: (shown: LineShaper.Displayed, decor: LineDecor)?
        for segment in 0..<(wrap?.segments ?? 1) {
          let top = g.segmentTop(row, segment)
          if top >= g.height { break }
          guard top + g.lineHeight > g.top else { continue }
          let key = LineLayoutCache.Segment(row: row, segment: segment)
          let range = SegmentRange(segment, of: wrap)
          var laid = cache.reuse(key, insertions, carets: needsCarets)
          if laid == nil {
            if read == nil {
              read = cache.read(
                g.rows.insertedCharacters.source(
                  line: row, start: start, next: row < lastRow ? end : nil, in: text))
            }
            let (shown, decor) = read!
            let units = range.units(in: shown)
            let piece = decor.segment(units)
            var shaped = cache.line(
              shown.segment(units, last: range.end == nil), tabColumns: tabColumns,
              config: source.config, fonts: fonts, carets: needsCarets || piece.needsCarets)
            shaped.decor = piece
            laid = cache.keep(key, insertions, shaped)
          }
          result.append(
            RowInFrame(
              row: row, start: start, end: end, segment: segment,
              indent: segment > 0 ? wrap?.indent ?? 0 : 0, laid: laid!,
              overlay: overlay.segment(range, map),
              characters: SegmentCharacters(
                spans: characters, inserted: inserted, range: range, map: map)))
        }
      }
    }
    cache.endFrame()
    return result
  }
}
