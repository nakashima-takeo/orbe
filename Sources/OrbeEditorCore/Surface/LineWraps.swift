import Foundation

/// 折り返した行——2 段目からの段の始まり（描く単位の位置。昇順）と、続きの段の字下げ（pt）。段の始まりが描く単位の数と
/// 同じなら、その段は打ち切った行の末尾の印だけを持つ。
public struct WrappedLine: Equatable, Sendable {
  public var starts: [Int32]
  public var indent: Float
  /// 最後の段より前の各段について、その段の終わりを決めるために読んだ、描く単位の区間の終わり（その位置を含まない）。
  /// これより後ろだけを変えた編集では、その段の終わりは変わらない（→ `LineWrap.Resume`）。
  public var ends: [Int32]

  public init(starts: [Int32], indent: Float, ends: [Int32]) {
    self.starts = starts
    self.indent = indent
    self.ends = ends
  }

  /// 段の数。
  public var segments: Int { starts.count + 1 }

  /// 段 `segment` の始まり（描く単位の位置）。
  public func start(of segment: Int) -> Int { segment == 0 ? 0 : Int(starts[segment - 1]) }

  /// 位置 `column`（描く単位）を含む段。段の境の位置は、`upstream`（付き）なら上の段の終わり、そうでなければ下の段の頭。
  public func segment(containing column: Int, upstream: Bool = false) -> Int {
    var low = 0
    var high = starts.count
    while low < high {
      let mid = (low + high) / 2
      let start = Int(starts[mid])
      if start < column || (start == column && !upstream) { low = mid + 1 } else { high = mid }
    }
    return low
  }
}

/// 行ごとの折り返し——行ごとの段の始まりと続きの段の字下げと、行の高さ（行高を 1 とする。段の数以上）の索引（何の幅で
/// 計算したかは持たない）。値として写せて、別のスレッドから読める。行と高さの行き来は木の深さに比例する。木
/// （`SummaryTree`）と同じモジュールに置く——木の操作が要素の型に特殊化される（他のモジュールから使うと、特殊化されない
/// 汎用の経路で走り、探索と置き換えが数倍遅い）。
///
/// 行の高さは、出どころの違う 2 つの値の和で、中に木を 2 本持つ。
/// - 段の数: 本文と幅で決まる。折り返しの木が持つ——要素は、1 段の行が続く範囲 1 つ（何行続いても要素 1 つにまとめる
///   ので、コードの文書では木は小さいまま）か、折り返した行 1 つ。
/// - 字の無い段の数: スクロールを共にする相手の面の、同じ順番の項目に揃えた分（`setBlankSegments` で書く）。字の無い
///   段の木が持つ——要素は、その数が同じ行の続き 1 つ（中身は数だけ）。どの行も 0 なら、木を持たない。
///
/// 2 本の木の行の数は、いつも同じ（行の数を変える口は `replace` だけ）。行の数が同じ置き換えは、字の無い段の数に
/// 触らない。
public struct LineWraps: Sendable {
  /// 折り返しの木の要素の中身——折り返した行 1 つか、1 段の行が続く数。
  enum Kind: Sendable {
    case wrapped(WrappedLine)
    case plain(Int)
  }

  /// 折り返しの木の要素。
  struct Element: TreeElement, Sendable {
    let kind: Kind
    let summary: Summary

    init(_ kind: Kind) {
      self.kind = kind
      switch kind {
      case .wrapped(let line): summary = Summary(lines: 1, segments: line.segments)
      case .plain(let count): summary = Summary(lines: count, segments: count)
      }
    }
  }

  /// 折り返しの木の要約——文書の行の数と段の数。
  struct Summary: TreeSummary {
    var lines: Int
    var segments: Int

    static let zero = Summary(lines: 0, segments: 0)

    static func + (lhs: Summary, rhs: Summary) -> Summary {
      Summary(lines: lhs.lines + rhs.lines, segments: lhs.segments + rhs.segments)
    }
  }

  private(set) var tree: SummaryTree<Element>
  /// 字の無い段の木（どの行も 0 なら nil）。行の数は `tree` と同じ。書くのは `LineWraps+BlankSegments.swift` の口だけ。
  var blanks: SummaryTree<BlankRun>?

  /// 行ごとの折り返し `lines`（1 段の行は nil）から組む（字の無い段は、どの行も 0）。
  public init(lines: [WrappedLine?]) {
    tree = SummaryTree(Self.elements(lines))
  }

  /// 行の数と、高さの合計と、木の要素の数。
  public var lineCount: Int { tree.summary.lines }
  public var height: Int { tree.summary.segments + (blanks?.summary.blank ?? 0) }
  public var elementCount: Int { tree.count + (blanks?.count ?? 0) }

  /// 字の無い段を持つ行が在る。
  public var hasBlankSegments: Bool { blanks != nil }

  /// 行 `line` より上の行の高さの合計。行の数より後ろの行は、1 行を高さ 1 として数え足す（負の行はそのまま）。
  public func height(before line: Int) -> Int {
    guard line > 0 else { return line }
    guard line < lineCount else { return height + line - lineCount }
    return segments(before: line) + blankSegments(before: line)
  }

  /// 行 `line` の高さ（行の外なら 1）。
  public func height(ofLine line: Int) -> Int {
    guard line >= 0, line < lineCount else { return 1 }
    return segments(ofLine: line) + blankSegments(ofLine: line)
  }

  /// 行 `line` の段の数（行の外なら 1）。
  public func segments(ofLine line: Int) -> Int {
    guard line >= 0, line < lineCount else { return 1 }
    let element = tree.locateElement(line, by: \.lines).summary
    return element.lines == 1 ? element.segments : 1
  }

  /// 行 `line` の字の無い段の数（行の外なら 0）。
  public func blankSegments(ofLine line: Int) -> Int {
    guard let blanks, line >= 0, line < lineCount else { return 0 }
    let run = blanks.locateElement(line, by: \.lines).summary
    return run.blank / run.lines
  }

  /// 行 `line` の折り返し（1 段の行と、行の外なら nil）。
  public func wrap(ofLine line: Int) -> WrappedLine? {
    guard line >= 0, line < lineCount else { return nil }
    let (index, _) = tree.locate(line, by: \.lines)
    if case .wrapped(let wrapped) = tree[index].kind { return wrapped }
    return nil
  }

  /// 上から高さ `unit`（0 始まり）の所にある行と、その行の上端からの高さ。高さの合計より後ろは、高さ 1 を 1 行として
  /// 数え足した行の頭（負の高さは、その数の行の頭）。字の無い段を持つ行が無ければ、折り返しの木を段の数で 1 度降りる。
  /// 在れば、2 本の木にまたがるので、行の番号で二分する——範囲は、段の数だけで引いた行（答えはそれ以下）と、そこまでの
  /// 字の無い段の数を引いた高さで引いた行（答えはそれ以上）に狭めてから。
  public func line(atHeight unit: Int) -> (line: Int, offset: Int) {
    guard unit >= 0 else { return (unit, 0) }
    guard unit < height else { return (lineCount + unit - height, 0) }
    guard blanks != nil else { return line(atSegment: unit) }
    let last = tree.summary.segments - 1
    var high = line(atSegment: min(unit, last)).line
    let floor = unit - blankSegments(before: high)
    var low = floor > 0 ? line(atSegment: min(floor, last)).line : 0
    while low < high {
      let middle = (low + high + 1) / 2
      if height(before: middle) <= unit { low = middle } else { high = middle - 1 }
    }
    return (low, unit - height(before: low))
  }

  /// 行の区間 `lines` を、行ごとの折り返し `replacement`（1 段の行は nil）に置き換える（行の数が変わってよい）。前後に
  /// 続く 1 段の行の要素は、置き換えた要素と 1 つにまとめる——打鍵のたびに、1 段の行の続きが細かく割れていかない。
  /// 行の数が変われば、字の無い段の数も同じ区間を置き換える（置き換えた行は 0）。同じなら触らない。
  public mutating func replace(_ lines: Range<Int>, with replacement: [WrappedLine?]) {
    precondition(lines.lowerBound >= 0 && lines.upperBound <= lineCount, "行の区間が木の外")
    if replacement.count != lines.count { replaceBlankLines([(lines, replacement.count)]) }
    let (low, high) = (lines.lowerBound, lines.upperBound)
    var first = low < lineCount ? tree.locate(low, by: \.lines).index : tree.count
    var end = high > low ? tree.locate(high - 1, by: \.lines).index + 1 : first
    if end == first, first < tree.count, low > tree.prefix(upTo: first).lines { end += 1 }
    if first > 0, isPlain(first - 1) { first -= 1 }
    if end < tree.count, isPlain(end) { end += 1 }
    let head = low - tree.prefix(upTo: first).lines
    let tail = (end < tree.count ? tree.prefix(upTo: end).lines : lineCount) - high
    var builder = Builder()
    builder.append(plain: head)
    for line in replacement { builder.append(line) }
    builder.append(plain: tail)
    tree.replaceSubrange(first..<end, with: builder.elements)
  }

  /// 置き換えの列 `edits`（行の区間は今の木の行で、昇順で重ならない）をまとめて当てる。区間の数が要素の数に比べて
  /// 多ければ（複数カーソルの打鍵）、要素を前から 1 度だけ読んで木を組み直す——区間ごとの置き換えは、1 区間ごとに木の
  /// 経路を写す。区間が少なければ、区間ごとに置き換える（組み直しは要素の数に比例する）。
  public mutating func replace(_ edits: [(lines: Range<Int>, with: [WrappedLine?])]) {
    guard !edits.isEmpty else { return }
    guard edits.count * 64 >= tree.count else {
      for edit in edits.reversed() { replace(edit.lines, with: edit.with) }
      return
    }
    replaceBlankLines(
      edits.lazy.filter { $0.with.count != $0.lines.count }.map { ($0.lines, $0.with.count) })
    var builder = Builder()
    var reader = Reader(tree.elements(from: 0))
    var line = 0
    for edit in edits {
      reader.take(edit.lines.lowerBound - line, into: &builder)
      reader.skip(edit.lines.count)
      for wrapped in edit.with { builder.append(wrapped) }
      line = edit.lines.upperBound
    }
    reader.take(lineCount - line, into: &builder)
    tree = SummaryTree(builder.elements)
  }

  /// どの行の高さも、段の数に戻す（字の無い段の数を、どの行も 0 にする）。
  public mutating func resetHeights() { blanks = nil }

  private func isPlain(_ index: Int) -> Bool {
    if case .plain = tree[index].kind { return true }
    return false
  }

  /// 行 `line`（`0..<行の数`）より上の段の数。
  private func segments(before line: Int) -> Int {
    // 折り返した行の要素は 1 行で、その行の頭では `line == before.lines`——1 段の行の続きの要素と同じ式になる。
    let before = tree.locate(line, by: \.lines).before
    return before.segments + line - before.lines
  }

  /// 上から `segment` 番目の段（`0..<段の合計`）の行と、その行の中の段。
  private func line(atSegment segment: Int) -> (line: Int, offset: Int) {
    let found = tree.locateElement(segment, by: \.segments)
    let before = found.before
    // 1 段の行の続きは段の数が行の数と同じで、折り返した行の要素は 1 行で 2 段以上。
    guard found.summary.segments > found.summary.lines else {
      return (before.lines + segment - before.segments, 0)
    }
    return (before.lines, segment - before.segments)
  }

  /// 行ごとの折り返しの列を、1 段の行の続きをまとめた要素の列にする。
  private static func elements(_ lines: some Collection<WrappedLine?>) -> [Element] {
    var builder = Builder()
    for line in lines { builder.append(line) }
    return builder.elements
  }

  /// 要素の列を組む。1 段の行（折り返さない行）は数だけで足し、隣り合う 1 段の行を要素 1 つにまとめる——1 段の行が何万行
  /// 続く所に掛かる置き換えでも、手間は置き換える行の数で決まる。
  private struct Builder {
    private var done: [Element] = []
    private var plain = 0

    mutating func append(plain count: Int) { plain += count }

    mutating func append(_ line: WrappedLine?) {
      guard let line else { return plain += 1 }
      flush()
      done.append(Element(.wrapped(line)))
    }

    private mutating func flush() {
      if plain > 0 { done.append(Element(.plain(plain))) }
      plain = 0
    }

    var elements: [Element] {
      mutating get {
        flush()
        return done
      }
    }
  }

  /// 木の要素を前から行の数で読む（1 段の行の続きは途中で切って読める）。
  private struct Reader {
    private var iterator: SummaryTree<Element>.Elements
    private var current: Kind?
    private var left = 0

    init(_ iterator: SummaryTree<Element>.Elements) { self.iterator = iterator }

    /// 次の `count` 行を `builder` へ写す。
    mutating func take(_ count: Int, into builder: inout Builder) {
      read(count, into: &builder, copies: true)
    }

    /// 次の `count` 行を読み飛ばす。
    mutating func skip(_ count: Int) {
      var unused = Builder()
      read(count, into: &unused, copies: false)
    }

    private mutating func read(_ count: Int, into builder: inout Builder, copies: Bool) {
      var count = count
      while count > 0 {
        if left == 0 {
          guard let element = iterator.next() else { return }
          current = element.kind
          left = element.summary.lines
        }
        let taken = min(count, left)
        if copies {
          switch current {
          case .wrapped(let line): builder.append(line)
          case .plain: builder.append(plain: taken)
          case nil: break
          }
        }
        left -= taken
        count -= taken
      }
    }
  }
}

extension LineWraps {
  /// 行を前から読む口——今の行から続く、同じ形の行のまとまり（1 段で、字の無い段の数が同じ行の続きは、その残りの数。
  /// 折り返した行は 1 行ずつ）の、行の数・段の数・高さ。行の終わりでは行の数が 0。木の要約だけを読む（折り返しの中身を
  /// 写さない）。
  public struct Cursor {
    private var wraps: SummaryTree<Element>.Elements
    private var runs: SummaryTree<BlankRun>.Elements?
    /// 折り返しの木と、字の無い段の木の、今の要素の残りの行の数。
    private var wrapLeft = 0
    private var runLeft = Int.max
    private var blank = 0
    public private(set) var count = 0
    public private(set) var segments = 1
    public private(set) var height = 1

    /// 行 `line`（`0...行の数`）から読む。
    public init(_ lines: LineWraps, from line: Int) {
      guard line < lines.lineCount else {
        wraps = lines.tree.elements(from: lines.tree.count)
        return
      }
      let (index, before) = lines.tree.locate(line, by: \.lines)
      wraps = lines.tree.elements(from: index)
      if let blanks = lines.blanks {
        let (run, passed) = blanks.locate(line, by: \.lines)
        runs = blanks.elements(from: run)
        loadRun()
        runLeft -= line - passed.lines
      }
      loadWrap()
      wrapLeft -= line - before.lines
      count = min(wrapLeft, runLeft)
    }

    /// `lines` 行（今のまとまりの行の数以下）進む。
    public mutating func advance(_ lines: Int) {
      wrapLeft -= lines
      if wrapLeft == 0 { loadWrap() }
      if runs != nil {
        runLeft -= lines
        if runLeft == 0 { loadRun() }
      }
      count = min(wrapLeft, runLeft)
    }

    private mutating func loadWrap() {
      guard let summary = wraps.nextSummary() else { return wrapLeft = 0 }
      wrapLeft = summary.lines
      segments = summary.lines == 1 ? summary.segments : 1
      height = segments + blank
    }

    private mutating func loadRun() {
      guard let run = runs?.next() else { return runLeft = 0 }
      runLeft = run.lines
      blank = run.each
      height = segments + blank
    }
  }
}
