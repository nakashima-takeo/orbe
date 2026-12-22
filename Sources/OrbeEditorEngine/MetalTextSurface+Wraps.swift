import AppKit
import OrbeEditorCore

/// 行ごとの折り返し——本文と、差し込んだ行が指す出どころの行の UTF-8 のバイト数の合計（相手どうしの 2 面では、
/// 2 面の和）が、面を作ったときの見え方の上限（`TextSurfaceStyle.wrapLimit`）以下なら、文書の行と差し込んだ行の全部の
/// 折り返しを main が同期で計算し、縦の並びに載せる。相手どうしの 2 面は、折り返すかが揃う。全部を計算し直すのは、取引の確定で
/// 本文の版・折り返しの幅・タブの刻みのどれかが、載せた折り返しと違うとき（文書と結んだ・本文を丸ごと置き換えた・大きさや
/// 行番号の列の桁や表示の構成が変わった・字下げの作法が変わった）と、並びを置き直して、折り返しを引き継げなかったとき。
/// 面自身の編集は、変わった文書の行だけを、その取引の中で計算し直す。差し込んだ行の折り返しは、出どころの行ごとに覚え
/// （→ `SourceWraps`）、並びを置き直すたびには計算し直さない。
extension MetalTextSurface {
  /// 差し込んだ行が指す全出どころの行の UTF-8 バイト数の合計。
  var insertedBytesTotal: Int { inserted.reduce(0) { $0 + $1.bytes } }

  /// 本文 `text` の面を折り返すか——本文と、今の並びの差し込んだ行が指す出どころの行の UTF-8 のバイト数の合計に、
  /// 相手の面の同じ合計を足した量が、上限（相手が居れば、2 面の上限の小さい方）以下。
  func wraps(_ text: TextRope) -> Bool {
    let limit = min(style.wrapLimit, partner?.style.wrapLimit ?? .max)
    return text.utf8Length + insertedBytesTotal + (partner?.wrapBytes ?? 0) <= limit
  }

  /// 折り返しているかが、今の字の量と食い違っている（相手の面の字の量が変わって、合計が上限を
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
        lines: LineWraps(
          lines: rows.insertedCharacters.wrap(0..<text.lineCount, in: text, metrics)),
        inserted: LineWraps(
          lines: insertedWraps(rows.insertedSources, width: width, tabWidth: tabWidth))))
    return before
  }

  /// 面自身の編集の束を当てた後の写し `content` で、折り返しを待つ行 `unwrapped`（`RowLayout.shift` が返したもの）を
  /// 折り返し直す。
  func rewrapEdited(_ content: SurfaceContent, _ unwrapped: RowLayout.Unwrapped) {
    guard let width = rows.wrapping?.width, let tabWidth = rows.wrapping?.tabWidth else { return }
    let text = content.text
    let metrics = wrapMetrics(width: width, tabWidth: tabWidth)
    let characters = rows.insertedCharacters
    let resumes = characters.placements == unwrapped.placements
    rows.rewrap(unwrapped, version: content.version) {
      characters.wrap($0, in: text, metrics, resuming: resumes ? $1 : nil)
    }
  }

  /// 並びを置き直すとき（取引の中）に引き継ぐ折り返しの状態——置き直す前の状態 `previous` の差し込んだ行の木の、全部か、
  /// 変わっていない先頭と末尾の行（`kept.lines`）を高さごと引き継ぎ、間だけを、置き直す差し込みの列 `insertions` の、
  /// 間の行の今の幅の折り返しに置き換える。折り返す字の量が上限を超えたら nil（確定で全部を組み直す）。
  func wrapping(
    continuing previous: RowLayout.Wrapping?, placing insertions: [RowInsertion], kept: KeptInserted
  ) -> RowLayout.Wrapping? {
    guard var next = previous, let text = bodySite.sourceContent?.text, wraps(text) else {
      return nil
    }
    guard case .ends(let head, let tail) = kept.lines else { return next }
    let replaced = head..<(next.inserted.lineCount - tail)
    let end = kept.items - kept.itemsBefore + replaced.upperBound
    guard head < end || !replaced.isEmpty else { return next }
    var middle: [RowLayout.InsertedRef?] = []
    var before = 0
    for insertion in insertions where before < end {
      guard case .lines(let lines) = insertion.content else { continue }
      let (from, to) = (max(head, before), min(end, before + lines.count))
      if from < to {
        for line in lines[(from - before)..<(to - before)] {
          middle.append(line.line.map { RowLayout.InsertedRef(source: line.source, line: $0) })
        }
      }
      before += lines.count
    }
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

  /// 差し込んだ行ごとの折り返し——`refs` は、行が指す出どころの添字と行（何も指さない行は nil）。並びを置いたときに引いた
  /// 各出どころの写しで、出どころの行ごとの覚えを引き、覚えに無い行だけを、幅 `width`・タブの刻み `tabWidth` で計算して
  /// 覚える。覚えの鍵（出どころの同一性・幅・タブの刻み）が違えば、その出どころの覚えだけを捨てて作り直す。
  func insertedWraps(
    _ refs: [RowLayout.InsertedRef?], width: Double, tabWidth: Double
  ) -> [WrappedLine?] {
    guard !refs.isEmpty else { return [] }
    guard !inserted.isEmpty else { return Array(repeating: nil, count: refs.count) }
    var metrics: LineWrap.Metrics?
    let characters = rows.insertedCharacters
    for sourceIndex in inserted.indices {
      guard refs.contains(where: { $0?.source == sourceIndex }) else { continue }
      let content = inserted[sourceIndex].content
      let owner = sourceIndex < rowSources.count ? rowSources[sourceIndex].value : nil
      var memo = inserted[sourceIndex].wraps
      inserted[sourceIndex].wraps = nil
      if memo?.matches(owner, width: width, tabWidth: tabWidth) != true {
        memo = SourceWraps(
          source: owner, width: width, tabWidth: tabWidth, lineCount: content.text.lineCount)
      }
      let resolved =
        metrics
        ?? {
          let created = wrapMetrics(width: width, tabWidth: tabWidth)
          metrics = created
          return created
        }()
      Self.fillSourceWraps(refs, source: sourceIndex, memo: &memo!) {
        characters.wrap($0, of: sourceIndex, in: content.text, resolved)
      }
      inserted[sourceIndex].wraps = memo
    }
    return Self.collectInsertedWraps(refs, from: inserted)
  }

  /// 出どころ `source` を指す行のうち、覚えに無い続く行をまとめて `wrap` で計算して `memo` に覚える。
  private nonisolated static func fillSourceWraps(
    _ refs: [RowLayout.InsertedRef?], source: Int, memo: inout SourceWraps,
    wrap: (Range<Int>) -> [WrappedLine?]
  ) {
    let slots = memo.slots.count
    var start = -1
    var end = -1
    for ref in refs {
      guard let ref, ref.source == source, ref.line >= 0, ref.line < slots, memo.claim(ref.line)
      else { continue }
      if ref.line == end {
        end += 1
        continue
      }
      if start >= 0 { memo.remember(start..<end, wrap(start..<end)) }
      (start, end) = (ref.line, ref.line + 1)
    }
    if start >= 0 { memo.remember(start..<end, wrap(start..<end)) }
  }

  private nonisolated static func collectInsertedWraps(
    _ refs: [RowLayout.InsertedRef?], from sources: [InsertedSource]
  ) -> [WrappedLine?] {
    var lines: [WrappedLine?] = []
    lines.reserveCapacity(refs.count)
    for ref in refs {
      guard let ref, sources.indices.contains(ref.source), let memo = sources[ref.source].wraps,
        ref.line >= 0, ref.line < memo.slots.count
      else {
        lines.append(nil)
        continue
      }
      lines.append(memo.wrap(ofLine: ref.line))
    }
    return lines
  }

  /// 差し込みの列 `insertions` の差し込んだ行が指す、各出どころの写し `contents` の行の UTF-8 のバイト数の合計（行の終わりの
  /// 改行を含む）。続く行は出どころごとに 1 つの区間にまとめ、区間が昇順に並べば本文の写しを前から 1 度だけ辿って引く。
  static func insertedBytes(_ insertions: [RowInsertion], in contents: [SurfaceContent]) -> [Int] {
    guard !contents.isEmpty else { return [] }
    var ends = Array(repeating: [Int](), count: contents.count)
    var ascending = Array(repeating: true, count: contents.count)
    for insertion in insertions {
      guard case .lines(let lines) = insertion.content else { continue }
      for line in lines {
        guard let row = line.line, contents.indices.contains(line.source) else { continue }
        let s = line.source
        if let last = ends[s].last, last == row {
          ends[s][ends[s].count - 1] = row + 1
          continue
        }
        if let last = ends[s].last, last > row { ascending[s] = false }
        ends[s].append(row)
        ends[s].append(row + 1)
      }
    }
    return contents.indices.map { s in
      let ranges = ends[s]
      guard !ranges.isEmpty else { return 0 }
      let text = contents[s].text
      guard ascending[s] else {
        return stride(from: 0, to: ranges.count, by: 2).reduce(0) {
          $0 + text.utf8Length(ofRows: ranges[$1]..<ranges[$1 + 1])
        }
      }
      let starts = text.utf8Starts(ofAscendingRows: ranges)
      var total = 0
      for index in stride(from: 0, to: starts.count, by: 2) {
        total += starts[index + 1] - starts[index]
      }
      return total
    }
  }
}

/// 差し込んだ行の出どころを弱く保持する枠（diff 終了後に古い版を握り続けない）。
@MainActor
struct WeakRowSource {
  weak var value: (any SurfaceRowSource)?
}

/// 差し込んだ行の出どころ 1 件から引いたもの（main だけが持つ）——並びを置いたときに引いた出どころの写し（差し込んだ行の
/// 折り返しを計算する本文）と、今の並びの差し込んだ行が指すその出どころの行の UTF-8 のバイト数の合計と、出どころの行ごとの
/// 折り返しの覚え。
struct InsertedSource {
  var content: SurfaceContent
  var bytes = 0
  var wraps: SourceWraps?
}

/// 差し込んだ行が指す出どころの行ごとの折り返しの覚え（main だけが持つ）——出どころ（同一性）と、折り返しの幅・
/// タブの刻みに対して計算したもの。出どころの写しの本文は、出どころが同じ間は変わらない（→ `SurfaceRowSource`）ので、
/// 鍵が同じ間は、行の折り返しも変わらない——行の中へ差し込む字が変わった行だけは、覚えを捨てる（→ `forget`）。指さなくなった
/// 行の分も、鍵が変わるまで持つ。出どころの行の番号で引く列で持つ（行の数だけ引いて足すので、表を引くより軽い。量は出どころの
/// 行の数で抑えられる）。
struct SourceWraps {
  /// 出どころ（弱く持つ——出どころが無くなれば、鍵は合わない）。
  weak var source: AnyObject?
  let width: Double
  let tabWidth: Double
  /// 出どころの行ごとの覚え——まだ計算していない（`unknown`）か、計算している途中（`pending`）か、1 段（`plain`）か、
  /// 折り返した行（`wrapped` の番号）。
  private(set) var slots: ContiguousArray<Int32>
  private(set) var wrapped: [WrappedLine] = []
  /// `wrapped` のうち、捨てた行の分の番号。
  private var vacant: [Int32] = []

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

  /// 出どころの行 `rows` の覚えを捨てる。
  mutating func forget(_ rows: [Int]) {
    for row in rows where row < slots.count {
      if slots[row] >= 0, slots[row] != Self.plain { vacant.append(slots[row]) }
      slots[row] = Self.unknown
    }
  }

  /// 出どころの行の区間 `rows` の折り返し `lines`（1 段の行は nil）を覚える。
  mutating func remember(_ rows: Range<Int>, _ lines: [WrappedLine?]) {
    for (row, line) in zip(rows, lines) {
      guard let line else {
        slots[row] = Self.plain
        continue
      }
      if let slot = vacant.popLast() {
        slots[row] = slot
        wrapped[Int(slot)] = line
      } else {
        slots[row] = Int32(wrapped.count)
        wrapped.append(line)
      }
    }
  }
}
