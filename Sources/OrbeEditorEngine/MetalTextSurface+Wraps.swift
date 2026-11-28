import AppKit
import OrbeEditorCore

/// 行ごとの折り返し——表示の構成が折り返す構成で、本文と、差し込んだ行が指す出どころの行の UTF-8 のバイト数の合計
/// （スクロールを共にする 2 面では、2 面の和）が上限以下なら、文書の行と差し込んだ行の全部の折り返しを main が同期で
/// 計算し、縦の並びに載せる。スクロールを共にする 2 面は、折り返すかが揃う。全部を計算し直すのは、取引の確定で
/// 本文の版・折り返しの幅・タブの刻みのどれかが、載せた折り返しと違うとき（文書と結んだ・本文を丸ごと置き換えた・大きさや
/// 行番号の列の桁や表示の構成が変わった・字下げの作法が変わった）と、並びを置き直して、折り返しを引き継げなかったとき。
/// 面自身の編集は、変わった文書の行だけを、その取引の中で計算し直す。差し込んだ行の折り返しは、出どころの行ごとに覚え
/// （→ `SourceWraps`）、並びを置き直すたびには計算し直さない。
extension MetalTextSurface {
  /// 折り返す字の量の上限（UTF-8 のバイト数）。窓の幅を変えたときに全部の行を折り返し直す main の 1 回の仕事が、
  /// 和文・ASCII の本文で 1 コマ（16ms）に収まる大きさ（書式文字が字の 3 つに 1 つを占める本文は、上限のすぐ下で 2 コマ
  /// （33ms）まで）。字の数でなくバイト数で数えるのは、折り返しの字 1 つあたりの手間が和文の字で重く、バイト数の方が字の
  /// 数より手間に近い物差しだから（手間は揃わない——同じバイト数で、和文の Markdown は ASCII の Swift の約 1.8 倍かかる）。
  static let wrapLimit = 2_400_000

  /// 本文 `text` の面を折り返すか——表示の構成が折り返す構成で、本文と、今の並びの差し込んだ行が指す出どころの行の UTF-8 の
  /// バイト数の合計に、スクロールを共にする相手の面の同じ合計を足した量が、上限以下。
  func wraps(_ text: TextRope) -> Bool {
    presentation.wraps
      && text.utf8Length + inserted.bytes + (partner?.wrapBytes ?? 0) <= Self.wrapLimit
  }

  /// 折り返しているかが、今の字の量と食い違っている（スクロールを共にする相手の面の字の量が変わって、合計が上限を
  /// またいだ）。
  var wrappingIsStale: Bool {
    guard let text = currentContent?.text else { return false }
    let wrapped = rows.wrapping != nil
    guard wraps(text) != wrapped else { return false }
    return wrapped || wrapWidth(lineCount: text.lineCount) != nil
  }

  /// 折り返しの幅（本文の区画の幅から半角 1 字ぶんを引いた幅。区画が幅を持たなければ nil）。
  func wrapWidth(lineCount: Int) -> Double? {
    let text = config.layout(size: size, lineCount: lineCount, rows: rows, arrangement: arrangement)
      .text
    guard text.width > 0, text.height > 0 else { return nil }
    return Double(text.width - config.cell)
  }

  /// 今のタブの刻み（pt）。
  var wrapTabWidth: Double { Double(config.tabWidth(columns: indentation.unit)) }

  /// 折り返しの寸法。「ほか N 字」の幅も、本文と同じく字ごとの幅の和で出す（打鍵のたびに N が変わる行で、印を組まない）。
  func wrapMetrics(width: Double, tabWidth: Double) -> LineWrap.Metrics {
    let config = config
    return LineWrap.Metrics(
      font: config.font, width: CGFloat(width), tabWidth: CGFloat(tabWidth), ascii: asciiWidths
    ) { omitted in
      let units = ContiguousArray(config.omittedLabel(omitted).utf16)
      let glyphs = GlyphFonts.glyphs(units, font: config.font)
      return config.cell + units.indices.reduce(0) { $0 + (glyphs.width(at: $1) ?? 0) }
    }
  }

  /// 取引の確定で、折り返しの状態を、写し `content` の本文と今の幅・タブの刻みに揃える。全部の行を計算し直して置いたか、
  /// 折り返しを外したら、その前の縦の並びを返す。
  func settleWraps(_ content: SurfaceContent?) -> RowLayout? {
    guard let content else { return nil }
    let text = content.text
    let tabWidth = wrapTabWidth
    guard wraps(text), let width = wrapWidth(lineCount: text.lineCount) else {
      guard rows.wrapping != nil else { return nil }
      let before = rows
      rows.setWrapping(nil)
      return before
    }
    if let current = rows.wrapping, current.width == width, current.tabWidth == tabWidth,
      current.lines.lineCount == text.lineCount, current.version == content.version
    {
      return nil
    }
    let before = rows
    let metrics = wrapMetrics(width: width, tabWidth: tabWidth)
    rows.setWrapping(
      RowLayout.Wrapping(
        width: width, tabWidth: tabWidth, version: content.version,
        lines: LineWraps(lines: LineWrap.wrap(rows: 0..<text.lineCount, in: text, metrics)),
        inserted: LineWraps(
          lines: insertedWraps(rows.insertedLines, width: width, tabWidth: tabWidth))))
    return before
  }

  /// 面自身の編集の束を当てた後の写し `content` で、折り返しを待つ行 `unwrapped`（`RowLayout.shift` が返したもの）を
  /// 折り返し直す。
  func rewrapEdited(_ content: SurfaceContent, _ unwrapped: RowLayout.Unwrapped) {
    guard let width = rows.wrapping?.width, let tabWidth = rows.wrapping?.tabWidth else { return }
    let text = content.text
    let metrics = wrapMetrics(width: width, tabWidth: tabWidth)
    rows.rewrap(unwrapped, version: content.version) {
      LineWrap.wrap(rows: $0, in: text, metrics, resuming: $1)
    }
  }

  /// 並びを置き直すとき（取引の中）に引き継ぐ折り返しの状態——置き直す前の状態 `previous` の差し込んだ行の木の、
  /// 変わっていない頭 `kept.head` 行と尻尾 `kept.tail` 行を高さごと引き継ぎ、間だけを、置き直す差し込んだ行の列の塊
  /// `blocks` の、間の行の今の幅の折り返しに置き換える。折り返す字の量が上限を超えたら nil（確定で全部を組み直す）。
  func wrapping(
    continuing previous: RowLayout.Wrapping?, placing blocks: LineBlocks, kept: KeptInserted
  ) -> RowLayout.Wrapping? {
    guard var next = previous, let text = bodySite.sourceContent?.text, wraps(text) else {
      return nil
    }
    let replaced = kept.head..<(next.inserted.lineCount - kept.tail)
    var middle: [InsertedLine] = []
    var before = 0
    let end = kept.items - kept.itemsBefore + replaced.upperBound
    for block in blocks where before < end {
      let (from, to) = (max(kept.head, before), min(end, before + block.lines.count))
      if from < to { middle += block.lines[(from - before)..<(to - before)] }
      before += block.lines.count
    }
    guard !middle.isEmpty || !replaced.isEmpty else { return next }
    next.inserted.replace(
      replaced, with: insertedWraps(middle, width: next.width, tabWidth: next.tabWidth))
    return next
  }

  /// 並びを置き直した後（取引の中）、幅・タブの刻みが今の面のものと合わなくなっていれば（行番号の列の桁が変わった・同じ
  /// 取引で表示の構成が替わった）、折り返しを外す（確定で全部を組み直す）。どの時点でも、並びは全部が折り返しているか、
  /// 全部が折り返していないかのどちらか。
  func dropStaleWrapping() {
    guard let wrapping = rows.wrapping, let text = bodySite.sourceContent?.text else { return }
    if wrapWidth(lineCount: text.lineCount) != wrapping.width || wrapTabWidth != wrapping.tabWidth {
      rows.setWrapping(nil)
    }
  }

  /// 差し込んだ行 `lines` ごとの折り返し（何も指さない行と、出どころの写しが無い行は 1 段）。並びを置いたときに引いた
  /// 出どころの写しで、出どころの行ごとの覚えを引き、覚えに無い行だけを、幅 `width`・タブの刻み `tabWidth` で計算して
  /// 覚える。覚えの鍵（出どころの同一性・幅・タブの刻み）が違えば、覚えを捨てて作り直す。
  func insertedWraps(
    _ lines: some Sequence<InsertedLine>, width: Double, tabWidth: Double
  ) -> [WrappedLine?] {
    let contents = lines.map(\.line)
    guard let content = inserted.content else {
      var plain = SourceWraps(source: nil, width: width, tabWidth: tabWidth, lineCount: 0)
      return Self.insertedWraps(contents, memo: &plain) { _ in [] }
    }
    var memo = inserted.wraps
    inserted.wraps = nil
    if memo?.matches(rowSource, width: width, tabWidth: tabWidth) != true {
      memo = SourceWraps(
        source: rowSource, width: width, tabWidth: tabWidth, lineCount: content.text.lineCount)
    }
    let metrics = wrapMetrics(width: width, tabWidth: tabWidth)
    let result = Self.insertedWraps(contents, memo: &memo!) {
      LineWrap.wrap(rows: $0, in: content.text, metrics)
    }
    inserted.wraps = memo
    return result
  }

  /// `insertedWraps` の、行の数に比例する仕事（差し込んだ行が指す出どころの行 `sources` の覚えを引く・覚えに無い、続く
  /// 行をまとめて `wrap` で計算して覚える）。行ごとの仕事を閉包に渡さない——main に隔離された閉包は、呼ぶたびに main で
  /// 呼ばれたかを確かめる（動的な隔離の確かめ）ので、行の数だけ呼ぶと重い。
  private nonisolated static func insertedWraps(
    _ sources: [Int?], memo: inout SourceWraps, wrap: (Range<Int>) -> [WrappedLine?]
  ) -> [WrappedLine?] {
    var rows: [Int] = []
    rows.reserveCapacity(sources.count)
    for source in sources {
      if let row = source, row < memo.slots.count { rows.append(row) } else { rows.append(-1) }
    }
    var start = -1
    var end = -1
    for row in rows where row >= 0 && memo.claim(row) {
      if row == end {
        end += 1
        continue
      }
      if start >= 0 { memo.remember(start..<end, wrap(start..<end)) }
      (start, end) = (row, row + 1)
    }
    if start >= 0 { memo.remember(start..<end, wrap(start..<end)) }
    var lines: [WrappedLine?] = []
    lines.reserveCapacity(rows.count)
    for row in rows { lines.append(row >= 0 ? memo.wrap(ofLine: row) : nil) }
    return lines
  }

  /// 差し込みの列 `insertions` の差し込んだ行が指す、写し `text` の行の UTF-8 のバイト数の合計（行の終わりの改行を含む）。
  /// 続く行は 1 つの区間にまとめ、区間が出どころの行の昇順に並べば（インラインの diff の削除行）、区間の両端の行頭を、
  /// 本文の写しを前から 1 度だけ辿って引く。
  static func insertedBytes(_ insertions: [RowInsertion], in text: TextRope?) -> Int {
    guard let text else { return 0 }
    var ends: [Int] = []
    var ascending = true
    for insertion in insertions {
      guard case .lines(let lines) = insertion.content else { continue }
      for line in lines {
        guard let row = line.line else { continue }
        if let last = ends.last, last == row {
          ends[ends.count - 1] = row + 1
          continue
        }
        if let last = ends.last, last > row { ascending = false }
        ends.append(row)
        ends.append(row + 1)
      }
    }
    guard ascending else {
      return stride(from: 0, to: ends.count, by: 2).reduce(0) {
        $0 + text.utf8Length(ofRows: ends[$1]..<ends[$1 + 1])
      }
    }
    let starts = text.utf8Starts(ofAscendingRows: ends)
    var total = 0
    for index in stride(from: 0, to: starts.count, by: 2) {
      total += starts[index + 1] - starts[index]
    }
    return total
  }
}

/// 差し込んだ行の出どころから引いたもの（main だけが持つ）——並びを置いたときに引いた出どころの写し（差し込んだ行の折り返しを
/// 計算する本文）と、今の並びの差し込んだ行が指す出どころの行の UTF-8 のバイト数の合計（折り返すかを決める量に足す）と、
/// 出どころの行ごとの折り返しの覚え。
struct InsertedSource {
  var content: SurfaceContent?
  var bytes = 0
  var wraps: SourceWraps?
}

/// 差し込んだ行が指す出どころの行ごとの折り返しの覚え（main だけが持つ）——出どころ（同一性）と、折り返しの幅・
/// タブの刻みに対して計算したもの。出どころの写しの本文は、出どころが同じ間は変わらない（→ `SurfaceRowSource`）ので、
/// 鍵が同じ間は、行の折り返しも変わらない。指さなくなった行の分も、鍵が変わるまで持つ。出どころの行の番号で引く列で
/// 持つ（行の数だけ引いて足すので、表を引くより軽い。量は出どころの行の数で抑えられる）。
struct SourceWraps {
  /// 出どころ（弱く持つ——出どころが無くなれば、鍵は合わない）。
  weak var source: AnyObject?
  let width: Double
  let tabWidth: Double
  /// 出どころの行ごとの覚え——まだ計算していない（`unknown`）か、計算している途中（`pending`）か、1 段（`plain`）か、
  /// 折り返した行（`wrapped` の番号）。
  private(set) var slots: ContiguousArray<Int32>
  private(set) var wrapped: [WrappedLine] = []

  static let unknown: Int32 = -2
  static let pending: Int32 = -1
  static let plain = Int32.max

  init(source: AnyObject?, width: Double, tabWidth: Double, lineCount: Int) {
    self.source = source
    self.width = width
    self.tabWidth = tabWidth
    slots = ContiguousArray(repeating: Self.unknown, count: lineCount)
  }

  /// 覚えの鍵が、出どころ `source`・幅 `width`・タブの刻み `tabWidth` と同じか（出どころが無ければ合わない）。
  func matches(_ source: AnyObject?, width: Double, tabWidth: Double) -> Bool {
    source != nil && self.source === source && self.width == width && self.tabWidth == tabWidth
  }

  /// 出どころの行 `row` をまだ計算していなければ、計算している途中にして true を返す。
  mutating func claim(_ row: Int) -> Bool {
    guard slots[row] == Self.unknown else { return false }
    slots[row] = Self.pending
    return true
  }

  /// 出どころの行 `row` の覚えた折り返し（1 段の行は nil）。
  func wrap(ofLine row: Int) -> WrappedLine? {
    let slot = slots[row]
    return slot >= 0 && slot != Self.plain ? wrapped[Int(slot)] : nil
  }

  /// 出どころの行の区間 `rows` の折り返し `lines`（1 段の行は nil）を覚える。
  mutating func remember(_ rows: Range<Int>, _ lines: [WrappedLine?]) {
    for (row, line) in zip(rows, lines) {
      guard let line else {
        slots[row] = Self.plain
        continue
      }
      slots[row] = Int32(wrapped.count)
      wrapped.append(line)
    }
  }
}
