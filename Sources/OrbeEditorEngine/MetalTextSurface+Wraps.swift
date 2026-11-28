import AppKit
import OrbeEditorCore

/// 行ごとの折り返し——表示の構成が折り返す構成で、本文と、差し込んだ行が指す出どころの行の UTF-8 のバイト数の合計が上限以下
/// なら、文書の行と差し込んだ行の全部の折り返しを main が同期で計算し、縦の並びに載せる。全部を計算し直すのは、取引の確定で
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
  /// バイト数の合計が上限以下。
  func wraps(_ text: TextRope) -> Bool {
    presentation.wraps && text.utf8Length + inserted.bytes <= Self.wrapLimit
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
        inserted: insertedWraps(rows.contents, width: width, tabWidth: tabWidth)))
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

  /// 並びを置き直した後（取引の中）、置き直す前の折り返しの状態 `previous` を引き継ぐ——差し込んだ行の列と出どころが
  /// 変わらなければ（`keepsLines`）差し込んだ行の木もそのまま、変われば今の幅で差し込んだ行の木を組み直す。上限を超えたか、幅・タブの刻みが今の面のものと合わなくなっていれば（行番号の列の桁が変わった・同じ取引で
  /// 表示の構成が替わった）、折り返しを外す（確定で全部を組み直す）。どの時点でも、並びは全部が折り返しているか、全部が
  /// 折り返していないかのどちらか。
  func wrapInsertedLines(continuing previous: RowLayout.Wrapping?, keepsLines: Bool) {
    guard let previous else { return }
    guard let text = bodySite.sourceContent?.text, wraps(text),
      wrapWidth(lineCount: text.lineCount) == previous.width, wrapTabWidth == previous.tabWidth
    else {
      if rows.wrapping != nil { rows.setWrapping(nil) }
      return
    }
    guard !keepsLines else { return }
    var next = previous
    next.inserted = insertedWraps(
      rows.contents, width: previous.width, tabWidth: previous.tabWidth)
    rows.setWrapping(next)
  }

  /// 塊の中身の列 `contents` の差し込んだ行ごとの折り返し（上から。何も指さない行と、出どころの写しが無い行は 1 段）。
  /// 並びを置いたときに引いた出どころの写しで、出どころの行ごとの覚えを引き、覚えに無い行だけを、幅 `width`・タブの刻み
  /// `tabWidth` で計算して覚える（続く行はまとめて計算する）。覚えの鍵（出どころの同一性と写しの版・幅・タブの刻み）が
  /// 違えば、覚えを捨てて作り直す。
  func insertedWraps(_ contents: [RowLayout.Content], width: Double, tabWidth: Double) -> LineWraps
  {
    var rows: [Int?] = []
    for case .lines(let lines) in contents { rows.append(contentsOf: lines.map(\.line)) }
    guard let content = inserted.content else { return LineWraps(lines: rows.map { _ in nil }) }
    var memo =
      inserted.wraps.flatMap {
        $0.matches(rowSource, version: content.version, width: width, tabWidth: tabWidth) ? $0 : nil
      }
      ?? SourceWraps(source: rowSource, version: content.version, width: width, tabWidth: tabWidth)
    inserted.wraps = nil
    var missing: [Range<Int>] = []
    for row in rows {
      guard let row, memo.lines[row] == nil else { continue }
      memo.lines[row] = .some(nil)
      if let last = missing.last, last.upperBound == row {
        missing[missing.count - 1] = last.lowerBound..<row + 1
      } else {
        missing.append(row..<row + 1)
      }
    }
    if !missing.isEmpty {
      let metrics = wrapMetrics(width: width, tabWidth: tabWidth)
      for range in missing {
        for (row, wrapped) in zip(range, LineWrap.wrap(rows: range, in: content.text, metrics)) {
          memo.lines[row] = .some(wrapped)
        }
      }
    }
    let result = LineWraps(lines: rows.map { row in row.flatMap { memo.lines[$0] ?? nil } })
    inserted.wraps = memo
    return result
  }

  /// 差し込みの列 `insertions` の差し込んだ行が指す、写し `text` の行の UTF-8 のバイト数の合計（行の終わりの改行を含む。
  /// 続く行はまとめて引く）。
  static func insertedBytes(_ insertions: [RowInsertion], in text: TextRope?) -> Int {
    guard let text else { return 0 }
    var total = 0
    var run: Range<Int>?
    for insertion in insertions {
      guard case .lines(let lines) = insertion.content else { continue }
      for line in lines {
        guard let row = line.line else { continue }
        if let current = run, current.upperBound == row {
          run = current.lowerBound..<row + 1
        } else {
          if let current = run { total += text.utf8Length(ofRows: current) }
          run = row..<row + 1
        }
      }
    }
    if let current = run { total += text.utf8Length(ofRows: current) }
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

/// 差し込んだ行が指す出どころの行ごとの折り返しの覚え（main だけが持つ）——出どころ（同一性と写しの版）と、折り返しの幅・
/// タブの刻みに対して計算したもの。出どころの写しの本文は、並びを置き直すまで変わらない（→ `SurfaceRowSource`）ので、
/// 鍵が同じ間は、行の折り返しも変わらない。指さなくなった行の分も、鍵が変わるまで持つ（量は出どころの行の数で抑えられる）。
struct SourceWraps {
  /// 出どころ（弱く持つ——出どころが無くなれば、鍵は合わない）。
  weak var source: AnyObject?
  let version: Int
  let width: Double
  let tabWidth: Double
  /// 出どころの行 → その行の折り返し（1 段の行は nil の値）。
  var lines: [Int: WrappedLine?] = [:]

  init(source: AnyObject?, version: Int, width: Double, tabWidth: Double) {
    self.source = source
    self.version = version
    self.width = width
    self.tabWidth = tabWidth
  }

  /// 覚えの鍵が、出どころ `source` の版 `version`・幅 `width`・タブの刻み `tabWidth` と同じか（出どころが無ければ合わない）。
  func matches(_ source: AnyObject?, version: Int, width: Double, tabWidth: Double) -> Bool {
    source != nil && self.source === source && self.version == version && self.width == width
      && self.tabWidth == tabWidth
  }
}
