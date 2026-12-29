import CoreText
import Foundation
import OrbeEditorCore

struct LaidOutLine {
  var fonts: [UInt16] = []
  var glyphs: [CGGlyph] = []
  var xs: [Float] = []
  var ys: [Float] = []
  var offsets: [ShownOffset] = []
  var width: CGFloat = 0
  var omitted = 0
  var omittedMark: OmittedMark?
  var carets: CaretMap?
  var decor: LineDecor

  struct OmittedMark {
    var fonts: [UInt16] = []
    var glyphs: [CGGlyph] = []
    var xs: [Float] = []
    var width: CGFloat

    init(_ shaped: ShapedLine, fonts registry: FontRegistry) {
      for run in shaped.runs {
        fonts.append(contentsOf: repeatElement(registry.id(run.font), count: run.glyphs.count))
        glyphs.append(contentsOf: run.glyphs)
        xs.append(contentsOf: run.xs.map(Float.init))
      }
      width = shaped.width
    }
  }

  init(_ shaped: ShapedLine, fonts registry: FontRegistry, decor: LineDecor) {
    self.decor = decor
    let raised = shaped.runs.contains { $0.ys.contains { $0 != 0 } }
    for run in shaped.runs {
      let font = registry.id(run.font)
      fonts.append(contentsOf: repeatElement(font, count: run.glyphs.count))
      glyphs.append(contentsOf: run.glyphs)
      xs.append(contentsOf: run.xs.map(Float.init))
      if raised { ys.append(contentsOf: run.ys.map(Float.init)) }
      offsets.append(contentsOf: run.offsets)
    }
    width = shaped.width
    omitted = shaped.omitted
  }
}

private struct Hashed<Value: Hashable>: Hashable {
  let value: Value
  let hash: Int

  init(_ value: Value) {
    self.value = value
    hash = value.hashValue
  }

  func hash(into hasher: inout Hasher) { hasher.combine(hash) }

  static func == (lhs: Self, rhs: Self) -> Bool { lhs.hash == rhs.hash && lhs.value == rhs.value }
}

private struct Bounded<Key: Hashable, Value> {
  struct Item {
    var value: Value
    var used: UInt64
    var weight: Int
  }

  private var items: [Hashed<Key>: Item] = [:]
  private(set) var weight = 0
  var count: Int { items.count }

  mutating func access<Result>(
    _ key: Hashed<Key>, now: UInt64, _ body: (inout Item) -> Result
  ) -> Result? {
    guard let index = items.index(forKey: key) else { return nil }
    items.values[index].used = now
    let before = items.values[index].weight
    let result = body(&items.values[index])
    weight += items.values[index].weight - before
    return result
  }

  mutating func insert(_ value: Value, for key: Hashed<Key>, weight: Int, now: UInt64) {
    while !items.isEmpty,
      items.count >= LineLayoutCache.capacity
        || self.weight + weight > LineLayoutCache.weightBudget
    {
      let cut = items.values.map(\.used).sorted()[items.count / 2]
      items = items.filter { $0.value.used > cut }
      self.weight = items.values.reduce(0) { $0 + $1.weight }
    }
    items[key] = Item(value: value, used: now, weight: weight)
    self.weight += weight
  }
}

final class LineLayoutCache {
  private struct Key: Hashable {
    let shown: LineShaper.Displayed
    let tabColumns: Int
  }

  struct Segment: Hashable {
    var row: Int
    var segment: Int
  }

  static let capacity = 4096
  static let weightBudget = 2_000_000

  private struct ReadKey: Hashable {
    let source: LineShaper.Source
    let linkSchemes: LinkDetector.Schemes
  }

  private var entries = Bounded<Key, LaidOutLine>()
  private var reads = Bounded<ReadKey, (shown: LineShaper.Displayed, decor: LineDecor)>()
  private var clock: UInt64 = 0
  var count: Int { entries.count }
  var weight: Int { entries.weight }

  private(set) var shapedInFrame = 0 {
    didSet { if shapedInFrame > oldValue { shapedTotal += shapedInFrame - oldValue } }
  }
  private(set) var shapedTotal = 0
  private(set) var readTotal = 0
  private struct Drawn {
    let laid: LaidOutLine
    let insertions: LineInsertions?
  }

  private var drawnRows: [Segment: Drawn] = [:]
  private var frameRows: [Segment: Drawn] = [:]
  private var rowsVersion: Int?
  private var rowsTabColumns: Int?
  private var rowsWrapWidth: Double?
  private var rowsLinkSchemes: LinkDetector.Schemes = .all
  private struct Widest {
    let version: Int
    let tabColumns: Int
    let width: CGFloat
  }

  private var widest: Widest?
  private let face: (font: CTFont, tabWidth: CGFloat)?

  init() {
    face = nil
  }

  init(font: CTFont, tabWidth: CGFloat) {
    face = (font, tabWidth)
  }

  func receive(_ edits: [RowEdit]) {
    for edit in edits where !edit.rolesOnly {
      drawnRows = Self.shifted(drawnRows, by: edit)
      rowsVersion = edit.version
    }
  }

  func beginFrame(
    version: Int, tabColumns: Int, wrapWidth: Double? = nil,
    linkSchemes: LinkDetector.Schemes = .all
  ) {
    if rowsVersion != version || rowsTabColumns != tabColumns || rowsWrapWidth != wrapWidth
      || rowsLinkSchemes != linkSchemes
    {
      drawnRows.removeAll(keepingCapacity: true)
    }
    rowsVersion = version
    rowsTabColumns = tabColumns
    rowsWrapWidth = wrapWidth
    rowsLinkSchemes = linkSchemes
    frameRows.removeAll(keepingCapacity: true)
    shapedInFrame = 0
  }

  func widestWidth(
    version: Int, tabColumns: Int, rows: Int, line: (Int) -> LaidOutLine
  ) -> CGFloat {
    if let widest, widest.version == version, widest.tabColumns == tabColumns {
      return widest.width
    }
    let width = (0..<rows).reduce(CGFloat(0)) { max($0, line($1).width) }
    widest = Widest(version: version, tabColumns: tabColumns, width: width)
    return width
  }

  func line(
    row: Int, insertions: LineInsertions? = nil, source: () -> LineShaper.Source, tabColumns: Int,
    config: SurfaceConfig, fonts: FontRegistry, carets: Bool = false
  ) -> LaidOutLine {
    let key = Segment(row: row, segment: 0)
    return reuse(key, insertions, carets: carets)
      ?? keep(
        key, insertions,
        line(source(), tabColumns: tabColumns, config: config, fonts: fonts, carets: carets))
  }

  func reuse(_ segment: Segment, _ insertions: LineInsertions?, carets: Bool) -> LaidOutLine? {
    guard let drawn = drawnRows[segment], !carets || drawn.laid.carets != nil,
      drawn.insertions == insertions
    else { return nil }
    frameRows[segment] = drawn
    return drawn.laid
  }

  func keep(
    _ segment: Segment, _ insertions: LineInsertions?, _ laid: LaidOutLine
  ) -> LaidOutLine {
    frameRows[segment] = Drawn(laid: laid, insertions: insertions?.detached)
    return laid
  }

  func endFrame() {
    swap(&drawnRows, &frameRows)
    frameRows.removeAll(keepingCapacity: true)
  }

  private static func shifted(_ rows: [Segment: Drawn], by edit: RowEdit) -> [Segment: Drawn] {
    let delta = edit.inserted - edit.rows.count
    var result: [Segment: Drawn] = [:]
    for (key, value) in rows {
      if key.row < edit.rows.lowerBound {
        result[key] = value
      } else if key.row >= edit.rows.upperBound {
        result[Segment(row: key.row + delta, segment: key.segment)] = value
      }
    }
    return result
  }

  func line(
    _ source: LineShaper.Source, tabColumns: Int, config: SurfaceConfig, fonts: FontRegistry,
    carets: Bool = false
  ) -> LaidOutLine {
    let found = read(source)
    var laid = line(
      found.shown, tabColumns: tabColumns, config: config, fonts: fonts,
      carets: carets || found.decor.needsCarets)
    laid.decor = found.decor
    return laid
  }

  func read(_ source: LineShaper.Source) -> (shown: LineShaper.Displayed, decor: LineDecor) {
    clock += 1
    let key = Hashed(ReadKey(source: source, linkSchemes: rowsLinkSchemes))
    if let found = reads.access(key, now: clock, { $0.value }) { return found }
    readTotal += 1
    let shown = LineShaper.display(source)
    let decor = LineDecor(source, schemes: rowsLinkSchemes)
    reads.insert(
      (shown, decor), for: key,
      weight: source.head.count + (source.original?.count ?? 0) + shown.units.count + decor.weight,
      now: clock)
    return (shown, decor)
  }

  func line(
    _ shown: LineShaper.Displayed, tabColumns: Int, config: SurfaceConfig, fonts: FontRegistry,
    carets: Bool
  ) -> LaidOutLine {
    clock += 1
    let key = Hashed(Key(shown: shown, tabColumns: tabColumns))
    let font = face?.font ?? config.font
    let tabWidth = face?.tabWidth ?? config.tabWidth(columns: tabColumns)
    let shape = { LineShaper.shape(shown, font: font, tabWidth: tabWidth) }
    let found = entries.access(key, now: clock) { item in
      if carets, item.value.carets == nil {
        shapedInFrame += 1
        let map = shape().carets
        item.value.carets = map
        item.weight += map.count
      }
      return item.value
    }
    if let found { return found }
    shapedInFrame += 1
    let shaped = shape()
    var line = LaidOutLine(shaped, fonts: fonts, decor: .empty)
    if carets { line.carets = shaped.carets }
    if line.omitted > 0 {
      line.omittedMark = LaidOutLine.OmittedMark(
        LineShaper.shape(config.omittedLabel(line.omitted), font: font), fonts: fonts)
    }
    entries.insert(
      line, for: key, weight: shown.units.count + line.glyphs.count + (line.carets?.count ?? 0),
      now: clock)
    return line
  }
}
