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

/// 行ごとの折り返し——行ごとの段の始まりと続きの段の字下げと、行の高さ（行高を 1 とする。段の数以上）を、要約つきの木に
/// 載せたもの（行と高さの索引。何の幅で計算したかは持たない）。木の要素は、1 段で高さ 1 の行が続く範囲 1 つ（何行続いても
/// 要素 1 つにまとめるので、コードの文書では木は小さいまま）か、折り返した行 1 つか、高さが段の数を超える行 1 つ。値として
/// 写せて、別のスレッドから読める。行と高さの行き来は木の深さに比例する。木（`SummaryTree`）と同じモジュールに置く——
/// 木の操作が要素の型に特殊化される（他のモジュールから使うと、特殊化されない汎用の経路で走り、探索と置き換えが数倍遅い）。
///
/// 高さが段の数を超えるのは、`setHeights` で書いた行だけ（スクロールを共にする相手の面の、同じ順番の項目に揃える）。
/// 折り返しを置き換えた行（`replace`）の高さは、段の数に戻る。
public struct LineWraps: Sendable {
  /// 木の要素の中身——折り返した行 1 つ（高さは段の数）か、1 段で高さ 1 の行が続く数か、高さが段の数を超える行 1 つ
  /// （折り返し——1 段なら nil——と高さ）。
  enum Kind: Sendable {
    case wrapped(WrappedLine)
    case plain(Int)
    case tall(WrappedLine?, height: Int)
  }

  /// 木の要素。
  struct Element: TreeElement, Sendable {
    let kind: Kind
    let summary: Summary

    init(_ kind: Kind) {
      self.kind = kind
      switch kind {
      case .wrapped(let line): summary = Summary(lines: 1, height: line.segments)
      case .plain(let count): summary = Summary(lines: count, height: count)
      case .tall(_, let height): summary = Summary(lines: 1, height: height)
      }
    }
  }

  /// 要素の要約——文書の行の数と、高さの合計。
  struct Summary: TreeSummary {
    var lines: Int
    var height: Int

    static let zero = Summary(lines: 0, height: 0)

    static func + (lhs: Summary, rhs: Summary) -> Summary {
      Summary(lines: lhs.lines + rhs.lines, height: lhs.height + rhs.height)
    }
  }

  private(set) var tree: SummaryTree<Element>

  /// 行ごとの折り返し `lines`（1 段の行は nil）から組む。
  public init(lines: [WrappedLine?]) {
    tree = SummaryTree(Self.elements(lines))
  }

  /// 行の数と、高さの合計と、木の要素の数。
  public var lineCount: Int { tree.summary.lines }
  public var height: Int { tree.summary.height }
  public var elementCount: Int { tree.count }

  /// 行 `line` より上の行の高さの合計。行の数より後ろの行は、1 行を高さ 1 として数え足す（負の行はそのまま）。
  public func height(before line: Int) -> Int {
    guard line > 0 else { return line }
    guard line < lineCount else { return height + line - lineCount }
    let (index, before) = tree.locate(line, by: \.lines)
    if case .plain = tree[index].kind { return before.height + line - before.lines }
    return before.height
  }

  /// 行 `line` の高さ（行の外なら 1）。
  public func height(ofLine line: Int) -> Int {
    guard line >= 0, line < lineCount else { return 1 }
    let (index, _) = tree.locate(line, by: \.lines)
    if case .plain = tree[index].kind { return 1 }
    return tree[index].summary.height
  }

  /// 行 `line` の折り返し（1 段の行と、行の外なら nil）。
  public func wrap(ofLine line: Int) -> WrappedLine? {
    guard line >= 0, line < lineCount else { return nil }
    let (index, _) = tree.locate(line, by: \.lines)
    switch tree[index].kind {
    case .wrapped(let wrapped): return wrapped
    case .tall(let wrapped, _): return wrapped
    case .plain: return nil
    }
  }

  /// 上から高さ `unit`（0 始まり）の所にある行と、その行の上端からの高さ。高さの合計より後ろは、高さ 1 を 1 行として
  /// 数え足した行の頭（負の高さは、その数の行の頭）。
  public func line(atHeight unit: Int) -> (line: Int, offset: Int) {
    guard unit >= 0 else { return (unit, 0) }
    guard unit < height else { return (lineCount + unit - height, 0) }
    let (index, before) = tree.locate(unit, by: \.height)
    switch tree[index].kind {
    case .plain: return (before.lines + unit - before.height, 0)
    case .wrapped, .tall: return (before.lines, unit - before.height)
    }
  }

  /// 行の区間 `lines` を、行ごとの折り返し `replacement`（1 段の行は nil）に置き換える（行の数が変わってよい）。前後に
  /// 続く 1 段の行の要素は、置き換えた要素と 1 つにまとめる——打鍵のたびに、1 段の行の続きが細かく割れていかない。
  public mutating func replace(_ lines: Range<Int>, with replacement: [WrappedLine?]) {
    precondition(lines.lowerBound >= 0 && lines.upperBound <= lineCount, "行の区間が木の外")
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

  /// 行の高さを書く（`edits` は行の昇順で、高さは行の段の数以上）。書くのは、最初の行から最後の行までの要素を 1 度
  /// 読んで組み直した、1 回の置き換え。
  public mutating func setHeights(_ edits: [(line: Int, height: Int)]) {
    guard let head = edits.first, let tail = edits.last else { return }
    precondition(head.line >= 0 && tail.line < lineCount, "行が木の外")
    var first = tree.locate(head.line, by: \.lines).index
    var end = tree.locate(tail.line, by: \.lines).index + 1
    if first > 0, isPlain(first - 1) { first -= 1 }
    if end < tree.count, isPlain(end) { end += 1 }
    var line = tree.prefix(upTo: first).lines
    let last = end < tree.count ? tree.prefix(upTo: end).lines : lineCount
    var builder = Builder()
    var reader = Reader(tree.elements(from: first))
    for edit in edits {
      reader.take(edit.line - line, into: &builder)
      builder.append(reader.line(), height: edit.height)
      line = edit.line + 1
    }
    reader.take(last - line, into: &builder)
    tree.replaceSubrange(first..<end, with: builder.elements)
  }

  /// どの行の高さも、段の数に戻す（高さが段の数を超える行が無ければ、木を変えない）。
  public mutating func resetHeights() {
    var elements = tree.elements(from: 0)
    var isTall = false
    while let element = elements.next(), !isTall {
      if case .tall = element.kind { isTall = true }
    }
    guard isTall else { return }
    var builder = Builder()
    var reader = Reader(tree.elements(from: 0))
    for _ in 0..<lineCount { builder.append(reader.line()) }
    tree = SummaryTree(builder.elements)
  }

  private func isPlain(_ index: Int) -> Bool {
    if case .plain = tree[index].kind { return true }
    return false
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

    /// 高さ `height`（段の数以上）の行を足す。
    mutating func append(_ line: WrappedLine?, height: Int) {
      let segments = line?.segments ?? 1
      precondition(height >= segments, "行の高さは段の数以上")
      guard height > segments else { return append(line) }
      flush()
      done.append(Element(.tall(line, height: height)))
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

    /// 次の 1 行の折り返し（1 段の行は nil）を読む。
    mutating func line() -> WrappedLine? {
      if left == 0, let element = iterator.next() {
        current = element.kind
        left = element.summary.lines
      }
      left -= 1
      switch current {
      case .wrapped(let line): return line
      case .tall(let line, _): return line
      case .plain, nil: return nil
      }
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
          case .tall(let line, let height): builder.append(line, height: height)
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
  /// 行を前から読む口——今の行から続く、同じ形の行のまとまり（1 段で高さ 1 の行の続きは、その残りの数。ほかの行は 1 行
  /// ずつ）の、行の数・段の数・高さ。行の終わりでは行の数が 0。
  public struct Cursor {
    private var iterator: SummaryTree<Element>.Elements
    public private(set) var count = 0
    public private(set) var segments = 1
    public private(set) var height = 1

    /// 行 `line`（`0...行の数`）から読む。
    public init(_ wraps: LineWraps, from line: Int) {
      guard line < wraps.lineCount else {
        iterator = wraps.tree.elements(from: wraps.tree.count)
        return
      }
      let (index, before) = wraps.tree.locate(line, by: \.lines)
      iterator = wraps.tree.elements(from: index)
      load()
      if count > 1 { count -= line - before.lines }
    }

    /// `lines` 行（今のまとまりの行の数以下）進む。
    public mutating func advance(_ lines: Int) {
      count -= lines
      if count == 0 { load() }
    }

    private mutating func load() {
      guard let element = iterator.next() else { return count = 0 }
      count = element.summary.lines
      height = count == 1 ? element.summary.height : 1
      switch element.kind {
      case .plain: segments = 1
      case .wrapped(let line): segments = line.segments
      case .tall(let line, _): segments = line?.segments ?? 1
      }
    }
  }
}
