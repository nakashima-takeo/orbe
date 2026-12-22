import OrbeEditorCore

/// 行の段 1 つの区間——始まりと、次の段の始まり（最後の段なら nil）。折り返さない行は、行全体の 1 段。
struct SegmentRange: Equatable {
  var start: ShownOffset
  var end: ShownOffset?

  /// 折り返し `wrap`（1 段の行なら nil）の行の段 `segment`。
  init(_ segment: Int, of wrap: WrappedLine?) {
    start = wrap?.start(of: segment) ?? 0
    end = wrap.flatMap { segment + 1 < $0.segments ? $0.start(of: segment + 1) : nil }
  }

  static let whole = SegmentRange(0, of: nil)

  /// 描く位置 `offset`（付き `upstream`）のキャレットをこの段に描くか——段の境の位置は、付きなら上の段の終わり、そうでなければ
  /// 下の段の頭。
  func holds(_ offset: ShownOffset, upstream: Bool) -> Bool {
    guard offset >= start, !(offset == start && start > 0 && upstream) else { return false }
    return end.map { offset < $0 || (offset == $0 && upstream) } ?? true
  }

  /// 描く位置の区間 `range` のうち、この段に描く分（位置は段の頭から。無ければ nil）。
  func part(of range: Range<ShownOffset>) -> Range<ShownOffset>? {
    let lower = max(range.lowerBound, start)
    let upper = end.map { min($0, range.upperBound) } ?? range.upperBound
    return lower < upper ? (lower..<upper).relative(to: start) : nil
  }

  /// 描く単位の列 `shown` の中の、段の区間。
  func units(in shown: LineShaper.Displayed) -> Range<ShownOffset> { start..<(end ?? shown.end) }
}

/// 1 行の、文書の列と描く位置の対応。差し込んだ字は、文書の列を持たない——差し込みの列 1 つが、差し込みの前と後ろの 2 つの
/// 描く位置を持ち、付き（`Cursor.upstream`）なら前、そうでなければ後ろを指す。
struct ShownMap: Hashable {
  /// 差し込み 1 か所——差し込む列と、差し込んだ字の描く位置。
  struct Insertion: Hashable {
    let column: Int
    var shown: Range<ShownOffset>
  }

  static let identity = ShownMap()

  /// 差し込み（列の昇順。字の無い差し込みは持たない）。空なら、列と描く位置は等しい。
  private(set) var insertions: [Insertion] = []

  init() {}

  /// 行へ字 `spans` を差し込んだときの対応。
  init(_ spans: ArraySlice<InsertedCharacters.Span>) {
    var added = 0
    for span in spans where !span.text.isEmpty {
      let column = span.columns.lowerBound
      let start = ShownOffset(column + added)
      added += span.text.count
      let shown = start..<start + span.text.count
      if let last = insertions.last, last.column == column {
        insertions[insertions.count - 1].shown = last.shown.lowerBound..<shown.upperBound
      } else {
        insertions.append(Insertion(column: column, shown: shown))
      }
    }
  }

  /// 列 `column` の描く位置。その列に差し込みがあれば、差し込みの後ろ（付き `upstream` なら前）。
  func shown(ofColumn column: Int, upstream: Bool = false) -> ShownOffset {
    let index = first { $0.column > column || (upstream && $0.column == column) }
    guard index > 0 else { return ShownOffset(column) }
    let last = insertions[index - 1]
    return last.shown.upperBound + (column - last.column)
  }

  /// 描く位置 `offset` より前にある本文の字の数。
  func column(at offset: ShownOffset) -> Int {
    let index = first { $0.shown.lowerBound > offset }
    guard index > 0 else { return offset.index }
    let last = insertions[index - 1]
    return last.column + max(0, last.shown.upperBound.distance(to: offset))
  }

  /// 列の区間 `columns` の字のうち、段 `segment` に描く字の区間（昇順。間の差し込みで分かれる。位置は段の頭から）。
  func shown(ofColumns columns: Range<Int>, in segment: SegmentRange) -> [Range<ShownOffset>] {
    guard !columns.isEmpty else { return [] }
    let upper = shown(ofColumn: columns.upperBound, upstream: true)
    let end = segment.end.map { min(upper, $0) } ?? upper
    var start = max(shown(ofColumn: columns.lowerBound), segment.start)
    var pieces: [Range<ShownOffset>] = []
    for insertion in insertions[first(where: { $0.shown.upperBound > start })...] {
      guard start < end, insertion.shown.lowerBound < end else { break }
      if start < insertion.shown.lowerBound { pieces.append(start..<insertion.shown.lowerBound) }
      start = insertion.shown.upperBound
    }
    if start < end { pieces.append(start..<end) }
    return pieces.map { $0.relative(to: segment.start) }
  }

  /// 描く位置 `offset` の本文の字と、間に差し込みの無い字の続き。
  func text(around offset: ShownOffset) -> Range<ShownOffset> {
    let next = first { $0.shown.lowerBound > offset }
    let lower = next > 0 ? insertions[next - 1].shown.upperBound : 0
    return lower..<(next < insertions.count ? insertions[next].shown.lowerBound : ShownOffset(.max))
  }

  /// 描く位置の区間 `range` に字の掛かる差し込み。
  func insertions(in range: Range<ShownOffset>) -> ArraySlice<Insertion> {
    let low = first { $0.shown.upperBound > range.lowerBound }
    return insertions[low..<max(low, first { $0.shown.lowerBound >= range.upperBound })]
  }

  /// `reaches` が真になる最初の差し込みの番号（昇順に偽から真へ 1 度だけ変わる条件で引く。無ければ差し込みの数）。
  private func first(where reaches: (Insertion) -> Bool) -> Int {
    var (low, high) = (0, insertions.count)
    while low < high {
      let middle = (low + high) / 2
      if reaches(insertions[middle]) { high = middle } else { low = middle + 1 }
    }
    return low
  }
}

/// 描く位置が指す字と、キャレットの位置。
extension ShownMap {
  /// 描く位置が指す字——本文の列 `column` の字か、その列の差し込みの `inserted` 文字目。
  struct Target: Equatable {
    var column: Int
    var inserted: Int?
  }

  func target(at offset: ShownOffset) -> Target {
    guard let insertion = insertion(at: offset), offset < insertion.shown.upperBound else {
      return Target(column: column(at: offset))
    }
    return Target(
      column: insertion.column, inserted: insertion.shown.lowerBound.distance(to: offset))
  }

  /// 字 `target` の描く位置。その差し込みか、その字が無ければ、列の描く位置。
  func shown(of target: Target) -> ShownOffset {
    let start = shown(ofColumn: target.column, upstream: true)
    guard let inserted = target.inserted, let insertion = insertion(at: start),
      inserted < insertion.shown.count
    else { return shown(ofColumn: target.column) }
    return start + inserted
  }

  /// 描く位置 `offset` に、段 `segment` の中で立つキャレットの列と付き。差し込みに接する位置は、段の中に描かれる端（前か後ろ）の
  /// うち近い方に立つ。どちらの端も段の中に描かれなければ、描く位置の近い方。
  func caret(at offset: ShownOffset, in segment: SegmentRange) -> (column: Int, upstream: Bool) {
    guard let insertion = insertion(at: offset) else {
      return (column(at: offset), offset == segment.end)
    }
    let (lower, upper) = (insertion.shown.lowerBound, insertion.shown.upperBound)
    let isBefore = segment.holds(lower, upstream: true)
    let isNearer = lower.distance(to: offset) <= offset.distance(to: upper)
    return (
      insertion.column, isBefore == segment.holds(upper, upstream: false) ? isNearer : isBefore
    )
  }

  /// 描く位置 `offset` を、両端を含めて字の範囲に含む差し込み（無ければ nil）。
  func insertion(at offset: ShownOffset) -> Insertion? {
    let index = first { $0.shown.upperBound >= offset }
    guard index < insertions.count, insertions[index].shown.lowerBound <= offset else { return nil }
    return insertions[index]
  }
}
