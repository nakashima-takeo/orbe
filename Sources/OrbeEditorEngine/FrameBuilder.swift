import CoreText
import Metal
import OrbeEditorCore

struct GlyphInstance {
  var position: SIMD2<Float>
  var size: SIMD2<Float>
  var uv: SIMD2<Float>
  var color: UInt32
  var pad: UInt32 = 0
}

struct ShapeInstance {
  var rect: SIMD4<Float>
  var color: UInt32
  var radius: Float
  var kind: UInt32
  var pattern: UInt32 = 0

  static let hatchPeriodLimit = 4095

  static func hatch(
    rect: SIMD4<Float>, contentTop: Double, color: UInt32, period: Int, width: Int
  ) -> ShapeInstance {
    let origin = Int(rect.x) + Int(contentTop)
    let offset = ((origin % period) + period) % period
    return ShapeInstance(
      rect: rect, color: color, radius: 0, kind: 2,
      pattern: UInt32(offset) | UInt32(period) << 12 | UInt32(width) << 24)
  }
}

final class FrameBuilder {
  private(set) var text: [[GlyphInstance]] = []
  private(set) var color: [[GlyphInstance]] = []
  private(set) var gutter: [[GlyphInstance]] = []
  var shapes: [ShapeInstance] = []
  var lineBackgrounds: [ShapeInstance] = []
  var characterShapes = OverlayShapes()
  var decorShapes: [ShapeInstance] = []
  var overlays = OverlayShapes()
  var highlightShapes: [ShapeInstance] = []
  private(set) var textScissor = MTLScissorRect(x: 0, y: 0, width: 0, height: 0)
  private(set) var gutterScissor = MTLScissorRect(x: 0, y: 0, width: 0, height: 0)
  private(set) var zoneScissor = MTLScissorRect(x: 0, y: 0, width: 0, height: 0)
  private(set) var lineScissor = MTLScissorRect(x: 0, y: 0, width: 0, height: 0)
  var longestLine: CGFloat = 0
  private(set) var textWidth: CGFloat = 0
  var minimap = MinimapFrame()
  var shadowShapes: [ShapeInstance] = []
  var overviewShapes: [ShapeInstance] = []
  var rulerSpans = RulerSpans()
  var zoneBoxes: [BoxInstance] = []
  var zoneImages: [[GlyphInstance]] = []
  var zoneSelectionShapes: [ShapeInstance] = []
  var gutterBoxes: [BoxInstance] = []
  var gutterImages: [[GlyphInstance]] = []
  var markImages: [[GlyphInstance]] = []
  var wide = WideFrame()
  var fieldLayers: [FieldLayer] = []
  var fieldRevealed = false

  var byteCount: Int {
    let fields = fieldLayers
    let glyphArrays =
      text + color + gutter + zoneImages + gutterImages + markImages + wide.images + wide.text
      + wide.color + fields.flatMap { $0.text + $0.color }
    let glyphs = glyphArrays.reduce(0) {
      $0 + (($1.count * MemoryLayout<GlyphInstance>.stride + 255) & ~255)
    }
    let boxes =
      ((zoneBoxes.count * MemoryLayout<BoxInstance>.stride + 255) & ~255)
      + ((gutterBoxes.count * MemoryLayout<BoxInstance>.stride + 255) & ~255)
      + ((wide.boxes.count * MemoryLayout<BoxInstance>.stride + 255) & ~255)
    let cells = minimap.chunks.reduce(0) {
      $0 + (($1.cells.count * MemoryLayout<MinimapCellInstance>.stride + 255) & ~255)
    }
    return
      ([
        lineBackgrounds, wide.shapes, shapes, decorShapes, overlays.under, highlightShapes,
        overlays.over, minimap.decorations, characterShapes.under, characterShapes.over,
        shadowShapes, overviewShapes, zoneSelectionShapes,
      ] + fields.flatMap { [$0.overlays.under, $0.overlays.over] })
      .reduce(boxes + glyphs + cells + ((MemoryLayout<GlyphInstance>.stride + 255) & ~255)) {
        $0 + (($1.count * MemoryLayout<ShapeInstance>.stride + 255) & ~255)
      }
  }

  struct Geometry {
    let scale: Double
    let width: Double
    let height: Double
    let scrollX: Double
    let scrollY: Double
    let top: Double
    let lineHeight: Double
    let column: Double
    let textRight: Double
    let rows: RowLayout

    func rowTop(_ row: Int) -> Double {
      top + rows.y(ofLine: row, scale: scale).rounded() - scrollY
    }

    func segmentTop(_ row: Int, _ segment: Int) -> Double {
      top + rows.y(ofSegment: segment, line: row, scale: scale).rounded() - scrollY
    }

    func rowBottom(_ row: Int) -> Double { segmentTop(row, rows.segments(ofLine: row)) }

    func blockTop(_ index: Int) -> Double {
      top + rows.top(ofBlock: index, scale: scale).rounded() - scrollY
    }

    func insertedTop(block index: Int, line: Int, segment: Int = 0) -> Double {
      let units = rows.insertedHeight(before: line, inBlock: index) + segment
      return top
        + (rows.top(ofBlock: index, scale: scale) + Double(units) * lineHeight).rounded()
        - scrollY
    }

    func extent(of row: LeadingMarkRow) -> (top: Double, bottom: Double) {
      let found = rows.extent(of: row, scale: scale)
      return (top + found.top.rounded() - scrollY, top + found.bottom.rounded() - scrollY)
    }
  }

  struct Context {
    let g: Geometry
    let palette: FramePalette
    let focused: Bool
    let atlas: GlyphAtlas
    let config: SurfaceConfig
    let tabColumns: Int
    let roles: RoleRuns
    let linkPointer: SIMD2<Double>?
    var pen: OverlayPen
    let fonts: FontRegistry
    let gutter: GutterColumns
    let arrangement: SurfaceArrangement
    var indent: Double = 0

    var originX: Double { g.column - g.scrollX + indent }

    func indented(_ indent: Float) -> Context {
      guard indent != 0 else { return self }
      var context = self
      let shift = Double(indent) * g.scale
      context.indent += shift
      context.pen.originX += shift
      return context
    }
  }

  struct Source {
    let material: FrameMaterial
    let position: SIMD2<Double>
    let limits: ScrollPhysics.Limits
    let caretVisible: Bool
    let pixels: (width: Int, height: Int)
    let atlas: GlyphAtlas
    let config: SurfaceConfig
    let minimapCells: MinimapCells
    let rulerRows: RulerRows
    let motion: OverviewMotion
    let time: Double
    let reduceMotion: Bool
    let baselines: Int
    let previousPlacement: MinimapLayout?
    let zones: ZoneResources
  }

  func build(_ source: Source, cache: LineLayoutCache, fonts: FontRegistry) {
    reset()
    let config = source.config
    guard let content = source.material.content, let palette = source.material.palette else {
      return
    }
    let s = Double(source.material.scale)
    let lineCount = content.text.lineCount
    let rows = source.material.rows
    let layout = config.layout(
      size: source.material.size, lineCount: lineCount, rows: rows,
      arrangement: source.material.arrangement)
    let g = Geometry(
      scale: s, width: Double(source.pixels.width), height: Double(source.pixels.height),
      scrollX: (source.position.x * s).rounded(), scrollY: (source.position.y * s).rounded(),
      top: (Double(source.material.arrangement.placing.inset) * s).rounded(),
      lineHeight: Double(config.lineHeight) * s,
      column: (Double(layout.column) * s).rounded(),
      textRight: (Double(layout.text.maxX) * s).rounded(), rows: rows)
    let focused = source.material.caret.focused
    let c = Context(
      g: g, palette: palette, focused: focused, atlas: source.atlas, config: config,
      tabColumns: source.material.tabColumns, roles: content.roles,
      linkPointer: source.material.linkPointer.map { SIMD2(Double($0.x) * s, Double($0.y) * s) },
      pen: OverlayPen(
        originX: g.column - g.scrollX, lineHeight: g.lineHeight,
        baseline: (Double(config.baseline) * s).rounded(), scale: s, cell: Double(config.cell),
        caretSize: config.caretSize, focused: focused, selection: palette.selection,
        inactiveSelection: palette.inactiveSelection, caret: palette.caret,
        activeClause: palette.text.color, markedUnderline: palette.markedUnderline,
        markedBackground: palette.markedBackground), fonts: fonts, gutter: layout.gutter,
      arrangement: source.material.arrangement)
    textScissor = Self.scissor(x: g.column, y: g.top, width: g.textRight - g.column, g)
    gutterScissor = Self.scissor(x: 0, y: g.top, width: g.column, g)
    zoneScissor = Self.scissor(x: 0, y: g.top, width: g.textRight, g)
    lineScissor = Self.scissor(x: 0, y: g.top, g)
    textWidth = layout.text.width
    if source.material.arrangement.placing.drawsOverview {
      drawOverview(layout, source, content, c)
    }
    guard g.height > g.top else { return }
    drawRows(source, content, cache: cache, c)
  }

  private func reset() {
    for i in text.indices { text[i].removeAll(keepingCapacity: true) }
    for i in color.indices { color[i].removeAll(keepingCapacity: true) }
    for i in gutter.indices { gutter[i].removeAll(keepingCapacity: true) }
    shapes.removeAll(keepingCapacity: true)
    lineBackgrounds.removeAll(keepingCapacity: true)
    characterShapes.removeAll()
    decorShapes.removeAll(keepingCapacity: true)
    overlays.removeAll()
    highlightShapes.removeAll(keepingCapacity: true)
    shadowShapes.removeAll(keepingCapacity: true)
    overviewShapes.removeAll(keepingCapacity: true)
    zoneBoxes.removeAll(keepingCapacity: true)
    gutterBoxes.removeAll(keepingCapacity: true)
    for i in zoneImages.indices { zoneImages[i].removeAll(keepingCapacity: true) }
    for i in gutterImages.indices { gutterImages[i].removeAll(keepingCapacity: true) }
    for i in markImages.indices { markImages[i].removeAll(keepingCapacity: true) }
    wide.removeAll()
    zoneSelectionShapes.removeAll(keepingCapacity: true)
    fieldLayers.removeAll(keepingCapacity: true)
    fieldRevealed = false
    longestLine = 0
    minimap.reset()
  }

  static func clipsRight(_ source: Source) -> Bool {
    let maximum = source.limits.maximum.x
    return min(max(0, source.position.x), maximum) < maximum - 0.5 / Double(source.material.scale)
  }

  struct VisibleGlyphs {
    let glyphs: Range<Int>
    let offsets: ClosedRange<ShownOffset>?
  }

  func visibleGlyphs(_ line: LaidOutLine, _ c: Context) -> VisibleGlyphs {
    let g = c.g
    let originX = c.originX
    let leftmost = Float((g.column - originX) / g.scale - Double(c.config.cell) * 4)
    let rightmost = Float((g.textRight - originX) / g.scale)
    let from = Self.lowerBound(line.xs, leftmost)
    guard from < line.glyphs.count, line.xs[from] <= rightmost else {
      return VisibleGlyphs(glyphs: from..<from, offsets: nil)
    }
    var (to, low, high) = (from, line.offsets[from], line.offsets[from])
    while to < line.glyphs.count, line.xs[to] <= rightmost {
      low = min(low, line.offsets[to])
      high = max(high, line.offsets[to])
      to += 1
    }
    return VisibleGlyphs(glyphs: from..<to, offsets: low...high)
  }

  struct Glyph {
    let font: UInt16
    let glyph: CGGlyph
    let x: Double
    let baseline: Double
  }

  func place(_ item: Glyph, _ ink: InkColor, _ layer: FrameBuilderLayer, _ c: Context) {
    guard let placed = Self.placed(item, ink, atlas: c.atlas) else { return }
    switch (layer, placed.isColor) {
    case (_, true): Self.append(placed.instance, to: &color, page: placed.page)
    case (.gutter, false): Self.append(placed.instance, to: &gutter, page: placed.page)
    case (.text, false): Self.append(placed.instance, to: &text, page: placed.page)
    }
  }

  struct PlacedGlyph {
    let instance: GlyphInstance
    let page: Int
    let isColor: Bool
  }

  static func placed(_ item: Glyph, _ ink: InkColor, atlas: GlyphAtlas) -> PlacedGlyph? {
    guard
      let (entry, pen) = atlas.glyph(
        font: item.font, glyph: item.glyph, x: item.x, dilation: ink.dilation)
    else { return nil }
    let instance = GlyphInstance(
      position: SIMD2(
        Float(pen) + Float(entry.left), Float(item.baseline.rounded(.up)) - Float(entry.top)),
      size: SIMD2(Float(entry.w), Float(entry.h)), uv: SIMD2(Float(entry.u), Float(entry.v)),
      color: entry.isColor ? 0xFFFF_FFFF : ink.color.packed)
    return PlacedGlyph(instance: instance, page: Int(entry.page), isColor: entry.isColor)
  }

  static func append(
    _ instance: GlyphInstance, to pages: inout [[GlyphInstance]], page: Int
  ) {
    while pages.count <= page { pages.append([]) }
    pages[page].append(instance)
  }

  private static func lowerBound(_ xs: [Float], _ value: Float) -> Int {
    var low = 0
    var high = xs.count
    while low < high {
      let mid = (low + high) / 2
      if xs[mid] < value { low = mid + 1 } else { high = mid }
    }
    return low
  }

  static func scissor(x: Double, y: Double, width: Double? = nil, _ g: Geometry) -> MTLScissorRect {
    let left = Int(min(max(0, x), g.width))
    let top = Int(min(max(0, y), g.height))
    let right = Int(min(max(Double(left), width.map { x + $0 } ?? g.width), g.width))
    return MTLScissorRect(
      x: left, y: top, width: max(0, right - left), height: max(0, Int(g.height) - top))
  }
}
