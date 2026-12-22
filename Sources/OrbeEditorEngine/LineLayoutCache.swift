import CoreText
import Foundation
import OrbeEditorCore

/// 行を組んだ結果をアトラスの言葉（フォントの番号・グリフ・x）に写したもの。色は入れない——描くときに役割から引くので、
/// 役割が届いても組み直さない。
struct LaidOutLine {
  var fonts: [UInt16] = []
  var glyphs: [CGGlyph] = []
  /// 行頭からの x（pt）。
  var xs: [Float] = []
  /// 基線からの y（pt、上が正）。全部 0 の行（ほとんどの行）では空。
  var ys: [Float] = []
  /// 組んだ列（行か段）の中の位置。
  var offsets: [ShownOffset] = []
  var width: CGFloat = 0
  /// 組んだ段の終わり（打ち切って描かない単位を含み、改行と行末の `\r` を除く。折り返さない行では行の中身の終わり
  /// ——`LineShaper.Source.end`）。
  var end: ShownOffset
  /// 打ち切って描かない単位の数と、行末に出す印（打ち切っていなければ nil）。
  var omitted = 0
  var omittedMark: OmittedMark?
  /// 組んだ列の中の位置と x の対応（キャレット・字の範囲の地・選択の地・強調の地・装備・横の「見えるところまで」が要る行
  /// だけ。要るまで作らない）。
  var carets: CaretMap?
  /// 行の装備の素。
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

  init(_ shaped: ShapedLine, end: ShownOffset, fonts registry: FontRegistry, decor: LineDecor) {
    self.end = end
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

/// 表の鍵と、そのハッシュ値。ハッシュ値は鍵を作るときに 1 度だけ出す——行の中身は 1 万字近くありうるので、表を引いて
/// 足すまでに、行の中身を何度も読んでハッシュ値を出さない。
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

/// 上限つきの表——ハッシュ値つきの鍵から値を引き、項目ごとに使った時刻と持つ単位の数（重み）を持つ。項目の数が
/// `capacity` に達するか、重みの合計が `weightBudget` を越えるなら、足す前に、古く使われたものから半分を捨てる。
private struct Bounded<Key: Hashable, Value> {
  struct Item {
    var value: Value
    var used: UInt64
    var weight: Int
  }

  private var items: [Hashed<Key>: Item] = [:]
  private(set) var weight = 0
  var count: Int { items.count }

  /// 鍵 `key` の項目を `body` で読み書きする（無ければ nil）。当たれば使った時刻を `now` にする。`body` は項目の値と重みを
  /// 変えてよい。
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

  /// 鍵 `key` に値 `value`（重み `weight`、使った時刻 `now`）を足す。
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

/// 描画スレッドの行の組版のキャッシュ（面ごと）。2 段で引く。組む単位は行の段（折り返さない行は行全体の 1 段）。
///
/// - 前のコマで描いた段（写しの版と行と段 → 組んだ結果）: 定常のスクロールでは見えている段のほとんどがここで当たり、行の
///   中身をコピーもハッシュもしない。本文の編集は変わった行の段だけを捨て、後ろの行をずらす。版かタブの桁か折り返しの幅か
///   リンク検出スキームが知らない形で変われば全部捨てる。行へ差し込む字は版に依らず変わるので、段ごとに比べる。
/// - 描く単位の列（行か段の中身）とタブの桁を鍵にした結果（フォントはキャッシュごとに固定——本文は面のフォント、入力欄は
///   入力欄のフォント）: 編集をまたいでも同じ中身の段は組み直さない。装備は行の中身とリンク検出スキームで決まる（段の中身
///   だけでは決まらない）ので、鍵にも結果にも入れず、引いた呼び手が置く。
///
/// 段を組む前に読む行（行の中身とリンク検出スキーム → 描く単位の列と装備の素）も、その組を鍵に覚える（→ `read`）——
/// 段の一部だけが前のコマに無い行・折り返しの幅が変わった行・差し込んだ行で、URL の検出と空白の走査を、コマごとに行全体で
/// 走らせない。どちらの表も、項目の数か、持つ単位の数（→ `Bounded`）が上限を越えたら、古く使われたものから半分を捨てる——
/// 長い行ばかりの文書でも覚える量が行の長さに比例して膨らまない。
final class LineLayoutCache {
  private struct Key: Hashable {
    let shown: LineShaper.Displayed
    let tabColumns: Int
  }

  /// 前のコマで描いた段の鍵——文書の行と、行の中の段。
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

  /// 段の表（重みは、行の中身・グリフ・キャレットの位置の単位の数）と、読みの表（重みは、行の中身・描く単位の列・装備の
  /// 単位の数）。
  private var entries = Bounded<Key, LaidOutLine>()
  private var reads = Bounded<ReadKey, (shown: LineShaper.Displayed, decor: LineDecor)>()
  private var clock: UInt64 = 0
  /// 段の表の項目の数と、持つ単位の数。
  var count: Int { entries.count }
  var weight: Int { entries.weight }

  /// このコマで組版した（どちらの段にも無かった）段の数と、面を結んでからの合計。
  private(set) var shapedInFrame = 0 {
    didSet { if shapedInFrame > oldValue { shapedTotal += shapedInFrame - oldValue } }
  }
  private(set) var shapedTotal = 0
  /// 行の中身を読んだ（読みの表に無かった）行の数の、面を結んでからの合計。
  private(set) var readTotal = 0
  /// 描いた段と、組んだときに行へ差し込んでいた字。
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
  /// 全行で最も広い行の幅と、それを測った版とタブの桁。
  private struct Widest {
    let version: Int
    let tabColumns: Int
    let width: CGFloat
  }

  private var widest: Widest?
  /// 組むフォントとタブの刻み（nil なら面のフォントと、桁から面の設定で出す刻み）。
  private let face: (font: CTFont, tabWidth: CGFloat)?

  init() {
    face = nil
  }

  init(font: CTFont, tabWidth: CGFloat) {
    face = (font, tabWidth)
  }

  /// 本文の編集を受け取る（前のコマで描いた段のうち、変わった行の段を捨てて後ろをずらす）。
  func receive(_ edits: [RowEdit]) {
    for edit in edits where !edit.rolesOnly {
      drawnRows = Self.shifted(drawnRows, by: edit)
      rowsVersion = edit.version
    }
  }

  /// コマを組み始める。前のコマの段が版 `version`・タブの桁 `tabColumns`・折り返しの幅 `wrapWidth`（折り返さなければ nil）・
  /// リンク検出スキーム `linkSchemes` のものでなければ全部捨てる。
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

  /// 版 `version` の `rows` 行のうち最も広い行の幅（pt。行 r の組んだ結果は `line(r)`）。同じ版とタブの桁の間は測った値を
  /// 返す——全行を引くのは版ごとに 1 回。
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

  /// このコマで描く行 `row` を、行全体を 1 段として組んだ結果。前のコマで描いた行に無ければ、行の中身 `source` を読んで
  /// 引く。`insertions` は行へ差し込む字。`carets` なら位置と x の対応も持たせる。
  func line(
    row: Int, insertions: LineInsertions? = nil, source: () -> LineShaper.Source, tabColumns: Int,
    config: SurfaceConfig, fonts: FontRegistry, carets: Bool = false
  ) -> LaidOutLine {
    let key = Segment(row: row, segment: 0)
    return redrawn(key, insertions, carets: carets)
      ?? drawing(
        key, insertions,
        line(source(), tabColumns: tabColumns, config: config, fonts: fonts, carets: carets))
  }

  /// 前のコマで描いた段 `segment` を、このコマでも描く。行へ差し込む字 `insertions` が組んだときと違うか、`carets` なのに位置と
  /// x の対応を持たなければ nil。
  func redrawn(_ segment: Segment, _ insertions: LineInsertions?, carets: Bool) -> LaidOutLine? {
    guard let drawn = drawnRows[segment], !carets || drawn.laid.carets != nil,
      drawn.insertions == insertions
    else { return nil }
    frameRows[segment] = drawn
    return drawn.laid
  }

  /// 段 `segment` を組んだ結果 `laid` を、このコマで描く（次のコマの「前のコマで描いた段」になる）。
  func drawing(
    _ segment: Segment, _ insertions: LineInsertions?, _ laid: LaidOutLine
  ) -> LaidOutLine {
    frameRows[segment] = Drawn(laid: laid, insertions: insertions?.detached)
    return laid
  }

  /// コマを組み終えた。このコマで描いた段が、次のコマの「前のコマで描いた段」になる。
  func endFrame() {
    swap(&drawnRows, &frameRows)
    frameRows.removeAll(keepingCapacity: true)
  }

  /// 編集 `edit` の後の行へ写す（変わった行の段は捨て、後ろの行はずらす）。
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

  /// 行の中身 `source` を行全体の 1 段として組んだ結果と装備の素。`carets` か装備があれば、位置と x の対応も持たせる。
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

  /// 行の中身 `source` の描く単位の列と装備の素。行の中身とリンク検出スキームを鍵に覚え、同じ条件の行は作り直さない。
  func read(_ source: LineShaper.Source) -> (shown: LineShaper.Displayed, decor: LineDecor) {
    clock += 1
    let key = Hashed(ReadKey(source: source, linkSchemes: rowsLinkSchemes))
    if let found = reads.access(key, now: clock, { $0.value }) { return found }
    readTotal += 1
    let shown = LineShaper.display(source)
    let decor = LineDecor(source, schemes: rowsLinkSchemes)
    reads.insert(
      (shown, decor), for: key, weight: source.head.count + shown.units.count + decor.weight,
      now: clock)
    return (shown, decor)
  }

  /// 描く単位の列 `shown`（行か段の中身）を組んだ結果（装備は空——呼び手が置く）。`carets` なら位置と x の対応も持たせる
  /// （覚えた結果に無ければ作って足す）。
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
    var line = LaidOutLine(
      shaped, end: shown.end + shown.omitted, fonts: fonts, decor: .empty)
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
