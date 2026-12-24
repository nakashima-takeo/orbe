import CoreText
import Metal
import OrbeEditorCore

/// グリフ 1 つ（px）。シェーダの `Glyph` と同じ並び。
struct GlyphInstance {
  var position: SIMD2<Float>
  var size: SIMD2<Float>
  var uv: SIMD2<Float>
  var color: UInt32
  var pad: UInt32 = 0
}

/// 図形 1 つ（px）。`kind` は 0 が角の丸い矩形、1 が右向きの三角、2 が斜線で塗る矩形、3 が水平破線。`pattern` は斜線・水平破線の模様（→ `hatch`・`dash`）。
/// シェーダの `Shape` と同じ並び。
struct ShapeInstance {
  var rect: SIMD4<Float>
  var color: UInt32
  var radius: Float
  var kind: UInt32
  var pattern: UInt32 = 0

  /// 斜線の横の周期の上限（px。`pattern` の 12 ビットに収める）。
  static let hatchPeriodLimit = 4095

  /// 斜線で塗る矩形——画素 (x, y)（矩形の左上から）が線になるのは、`(x + y + 起点のずれ)` を横の周期 `period` で割った
  /// 余りが、線の横の幅 `width` より小さいとき。起点のずれは、矩形の左上の「面の横の位置 + 本文の縦の位置 `contentTop`」
  /// を周期で割った余りで、ここで計算して添える（本文の縦の位置は大きな数になりうるので、シェーダの単精度では足さない）。
  /// `pattern` は下位から、起点のずれ 12 ビット・横の周期 12 ビット・線の横の幅 8 ビット。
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

/// 1 コマの中身を組み立てる（描画スレッドだけ。配列は面ごとに使い回す）。重ねる順は `Renderer.encode` が持つ。
///
/// 行の位置は上端の余白 + 縦の並び（`RowLayout`。差し込みも折り返しも無ければ行 × 行高）。折り返した行（文書の行と
/// 差し込んだ行）は段ごとに、main が縦の並びに載せた段の始まりで分けて組み、続きの段は字下げの分だけ右に置く。見えている
/// 段と差し込んだ行だけその場で組版し（キャッシュする）、字の色は段ごとに、横に見えている字の区間の役割を役割の並びから
/// 引いて決める（長い行でも行全体の役割は引かない）。スクロール量は装置の画素に揃える（字がにじまない）。
final class FrameBuilder {
  private(set) var text: [[GlyphInstance]] = []
  private(set) var color: [[GlyphInstance]] = []
  private(set) var gutter: [[GlyphInstance]] = []
  var shapes: [ShapeInstance] = []
  /// 行の型の地（行番号の列の左端から面の右端まで。いちばん下の層）。
  var lineBackgrounds: [ShapeInstance] = []
  /// 字の範囲の地と取り消し線（本文の列に切り取る）。
  var characterShapes = OverlayShapes()
  /// 行の装備（空白の丸点・URL の下線。本文の列に切り取る）。
  var decorShapes: [ShapeInstance] = []
  /// 本文の行に重ねるもの——選択の地と未確定の文字の地、未確定の文字の下線・キャレット・落とす位置の印（本文の列に
  /// 切り取る）。
  var overlays = OverlayShapes()
  /// 強調の地（本文の列に切り取る）。
  var highlightShapes: [ShapeInstance] = []
  private(set) var textScissor = MTLScissorRect(x: 0, y: 0, width: 0, height: 0)
  private(set) var gutterScissor = MTLScissorRect(x: 0, y: 0, width: 0, height: 0)
  /// 絵の差し込みの箱の切り取り——行番号の列と本文の区画（箱の影は行番号の列にも落ちる。行番号と印はその上に描く）。
  private(set) var zoneScissor = MTLScissorRect(x: 0, y: 0, width: 0, height: 0)
  /// 行の型の地の切り取り——上端の余白の下の、面の幅いっぱい。
  private(set) var lineScissor = MTLScissorRect(x: 0, y: 0, width: 0, height: 0)
  /// 組んだ行のうち最も長い幅（pt。末尾の「ほか N 字」を含む）と、本文の区画の幅（pt）。
  var longestLine: CGFloat = 0
  private(set) var textWidth: CGFloat = 0
  /// このコマのミニマップ。
  var minimap = MinimapFrame()
  /// 影（上端・ミニマップの左）と、俯瞰の図形（ミニマップの帯・縦横のスクロールバーと印）。
  var shadowShapes: [ShapeInstance] = []
  var overviewShapes: [ShapeInstance] = []
  /// スクロールバーの印の縦の区間（元が変わったときだけ作り直す）。
  var rulerSpans = RulerSpans()
  /// 絵の差し込みの箱・画像（画像の地図の頁ごと）・文の選択の地（本文の列に切り取る）。
  var zoneBoxes: [BoxInstance] = []
  var zoneImages: [[GlyphInstance]] = []
  var zoneSelectionShapes: [ShapeInstance] = []
  /// 操作ガターのボタン箱・アイコン画像（行番号の列の切り取りの中で、行番号・図形の上、頭の印の下に描く）。
  var gutterBoxes: [BoxInstance] = []
  var gutterImages: [[GlyphInstance]] = []
  /// 行の頭の印の絵の画像（画像の地図の頁ごと。行番号の列の切り取りの中で、行番号と頭の線の上に描く）。
  var markImages: [[GlyphInstance]] = []
  /// 面の幅の層——畳みの帯（行の型の地の切り取りの中で、行の型の地のすぐ上に描く）。
  var wide = WideFrame()
  /// 見えている入力欄の層。
  var fieldLayers: [FieldLayer] = []
  /// このコマで入力欄の横の送りが動いた（main へ知らせる）。
  var fieldRevealed = false

  /// GPU の buffer に要る大きさ（配列ごとに 256 バイトに揃える）。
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

  /// px の座標系（左上が原点）。
  struct Geometry {
    let scale: Double
    let width: Double
    let height: Double
    let scrollX: Double
    let scrollY: Double
    let top: Double
    let lineHeight: Double
    let column: Double
    /// 本文の区画の右端（ミニマップの左端）。
    let textRight: Double
    /// 縦の並び（pt。px へは `scale` を掛けて引く）。
    let rows: RowLayout

    /// 文書の行の上端の y。
    func rowTop(_ row: Int) -> Double {
      top + rows.y(ofLine: row, scale: scale).rounded() - scrollY
    }

    /// 文書の行の上端から `segment` 段下の所の上端の y。
    func segmentTop(_ row: Int, _ segment: Int) -> Double {
      top + rows.y(ofSegment: segment, line: row, scale: scale).rounded() - scrollY
    }

    /// 文書の行の字の下端の y（最後の段の下端。その行の下の差し込みは含めない）。
    func rowBottom(_ row: Int) -> Double { segmentTop(row, rows.segments(ofLine: row)) }

    /// 塊 `index`（絵の差し込み）の上端の y。
    func blockTop(_ index: Int) -> Double {
      top + rows.top(ofBlock: index, scale: scale).rounded() - scrollY
    }

    /// 塊 `index` の中の `line` 行目の上端から `segment` 段下の所の上端の y。
    func insertedTop(block index: Int, line: Int, segment: Int = 0) -> Double {
      let units = rows.insertedHeight(before: line, inBlock: index) + segment
      return top
        + (rows.top(ofBlock: index, scale: scale) + Double(units) * lineHeight).rounded()
        - scrollY
    }

    /// 印の行 `row` の上端と下端の y。
    func extent(of row: LeadingMarkRow) -> (top: Double, bottom: Double) {
      let found = rows.extent(of: row, scale: scale)
      return (top + found.top.rounded() - scrollY, top + found.bottom.rounded() - scrollY)
    }
  }

  /// 1 コマの間だけ使う、描く先の座標系と色・アトラス・見え方。
  struct Context {
    let g: Geometry
    let palette: FramePalette
    /// 面に焦点があるか（選択の地の色）。
    let focused: Bool
    let atlas: GlyphAtlas
    let config: SurfaceConfig
    /// タブの桁（インデントの単位）。
    let tabColumns: Int
    /// 役割の並び（字と下線の色）。
    let roles: RoleRuns
    /// ⌘ を押している間の本文の上のポインタ（px）。焦点が無ければ nil。
    let linkPointer: SIMD2<Double>?
    /// 本文の行に重ねるもの（選択・キャレット・未確定の文字・落とす位置）の筆。
    var pen: OverlayPen
    let fonts: FontRegistry
    /// 行番号の列の中の配置と、表示の構成のうち配置と描き方に効くもの。
    let gutter: GutterColumns
    let arrangement: SurfaceArrangement
    /// 続きの段の字下げ（px）。
    var indent: Double = 0

    /// 本文の行頭の x（px。横の送りを引き、続きの段では字下げを足したもの）。
    var originX: Double { g.column - g.scrollX + indent }

    /// 段の字下げ `indent`（pt）だけ右に描く文脈。
    func indented(_ indent: Float) -> Context {
      guard indent != 0 else { return self }
      var context = self
      let shift = Double(indent) * g.scale
      context.indent += shift
      context.pen.originX += shift
      return context
    }
  }

  /// 1 コマを組む元。
  struct Source {
    let material: FrameMaterial
    let position: SIMD2<Double>
    /// その位置の範囲（俯瞰は端を越えている間も端の位置を表す）。
    let limits: ScrollPhysics.Limits
    /// このコマでキャレットを描くか（点滅と焦点）。
    let caretVisible: Bool
    /// 描く先の大きさ（px）。
    let pixels: (width: Int, height: Int)
    let atlas: GlyphAtlas
    let config: SurfaceConfig
    let minimapCells: MinimapCells
    let rulerRows: RulerRows
    /// 帯とつまみの濃さの時間の動きと、このコマの時刻、動きを減らす設定。
    let motion: OverviewMotion
    let time: Double
    let reduceMotion: Bool
    /// 横の範囲の基準を取り直した測定の回数（`ScrollBox.baselines`）。
    let baselines: Int
    /// 前のコマのミニマップの配置（揺れ止め）。
    let previousPlacement: MinimapLayout?
    /// 絵の差し込みを描く持ち物（画像の地図・入力欄の組版のキャッシュ）。
    let zones: ZoneResources
  }

  /// コマを組む（組版のキャッシュのコマは呼び手が始めてある——`Renderer.begin`）。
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

  /// 前のコマの材料を空にする（配列の容量は残す）。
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

  /// 本文が右にまだ続く（横に隠れている部分がある）か。
  static func clipsRight(_ source: Source) -> Bool {
    let maximum = source.limits.maximum.x
    return min(max(0, source.position.x), maximum) < maximum - 0.5 / Double(source.material.scale)
  }

  /// 横に見えている字——グリフの番号の区間と、その字の段の中の位置の範囲（見えている字が無ければ nil）。行番号の列の下に
  /// 隠れる字（左に 4 桁の余裕を残す）と本文の区画の右の外の字は含めない。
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

  /// 置くグリフ 1 つ（x・基線は px。基線は y が下向きの座標）。
  struct Glyph {
    let font: UInt16
    let glyph: CGGlyph
    let x: Double
    let baseline: Double
  }

  /// グリフを置く。横の置き方はアトラスが Core Graphics と同じに決める。縦は装置の画素に揃え、端数は Core Graphics と
  /// 同じく下向きへ切り上げる。
  func place(_ item: Glyph, _ ink: InkColor, _ layer: FrameBuilderLayer, _ c: Context) {
    guard let placed = Self.placed(item, ink, atlas: c.atlas) else { return }
    switch (layer, placed.isColor) {
    case (_, true): Self.append(placed.instance, to: &color, page: placed.page)
    case (.gutter, false): Self.append(placed.instance, to: &gutter, page: placed.page)
    case (.text, false): Self.append(placed.instance, to: &text, page: placed.page)
    }
  }

  /// アトラスに置いたグリフ——instance と、アトラスの頁と、色付きの字か。
  struct PlacedGlyph {
    let instance: GlyphInstance
    let page: Int
    let isColor: Bool
  }

  /// グリフをアトラス `atlas` に置く（頁が埋まって置けなければ nil）。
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

  /// `xs` の中で `value` 以上の最初の位置（左から右の字は x が増えていく）。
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
