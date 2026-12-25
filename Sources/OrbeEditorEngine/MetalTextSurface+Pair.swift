import AppKit
import OrbeEditorCore

/// 取引の中で、対を揃え直す項目（→ `RowLayout.pair`）。面は、並びが変わるたびに、どこが変わったかをここに記録する。
/// 取引 1 つの中だけの値で、確定をまたがない——確定の後は、対を持つ項目の全部が揃っている。
///
/// 持ち方は 2 つ。項目の数と並びを変えない変化（面自身の編集で、行の数を変えないもの）は、項目の区間の列のまま持つ——
/// 離れた行を変えても、間の対は辿らない。項目の列が入れ替わる変化（並びの置き直し・行の数を変える編集）は、項目の列の
/// うち「変わっていない先頭の数と末尾の数」にまとめる。
struct Unpaired {
  /// 項目の区間（今の番号。項目の列が入れ替わるまで）。
  private(set) var ranges: [Range<Int>] = []
  /// 項目の列のうち、変わっていない先頭の数と末尾の数（項目の列が入れ替わった後）。
  private(set) var kept: (head: Int, tail: Int)?
  /// 取引の前からの、項目の数の増減。
  private(set) var delta = 0
  /// 全部の項目を揃え直す（全部の行の折り返し直し・折り返しを外す・相手を持ち始める）。
  var all = false

  /// 項目 `items`（今の番号）の段の数が変わった。`count` は項目の数（変わらない）。
  mutating func note(_ items: Range<Int>, count: Int) {
    guard !all else { return }
    guard let kept else { return ranges.append(items) }
    self.kept = (min(kept.head, items.lowerBound), min(kept.tail, count - items.upperBound))
  }

  /// 項目の列が、先頭の `head` 個と末尾の `tail` 個を残して入れ替わった。`before` は入れ替わる前の項目の数、`count` は今の数。
  /// 何も入れ替わっていなければ（数が同じで、残した数が全部に届く）、区間の列を畳まない。
  mutating func note(head: Int, tail: Int, before: Int, count: Int) {
    guard !all, head + tail < count || before != count else { return }
    var (head, tail) = (head, tail)
    if let kept { (head, tail) = (min(head, kept.head), min(tail, kept.tail)) }
    for range in ranges {
      head = min(head, range.lowerBound)
      tail = min(tail, before - range.upperBound)
    }
    ranges = []
    kept = (head, tail)
    delta += count - before
  }

  /// 変わった項目のうち、いちばん上の番号（変わっていなければ nil）。
  var first: Int? {
    all ? 0 : kept?.head ?? ranges.map(\.lowerBound).min()
  }

  /// 項目の数が `count` の並びで、これより下の項目は変わっていない、という番号（変わっていなければ 0）。
  fileprivate func end(count: Int) -> Int {
    kept.map { count - $0.tail } ?? ranges.map(\.upperBound).max() ?? 0
  }

  /// 2 面の変化 `a`・`b`（項目の数は `counts`）から、揃え直す対。始まりは、2 面の変わった所の上の方から。終わりは、2 面の
  /// 項目の数の増減が同じなら、どちらも変わっていない所の手前まで——それより下の対は、前と同じ 2 項目のまま。増減が違えば、
  /// 最後の項目まで。
  static func span(_ a: Unpaired, _ b: Unpaired, counts: (Int, Int)) -> RowLayout.PairSpan? {
    if a.all || b.all { return .all }
    if a.kept == nil, b.kept == nil {
      let ranges = (a.ranges + b.ranges).sorted { $0.lowerBound < $1.lowerBound }
      var merged: [Range<Int>] = []
      for range in ranges {
        if let last = merged.last, range.lowerBound <= last.upperBound {
          merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
        } else {
          merged.append(range)
        }
      }
      return merged.isEmpty ? nil : .items(merged)
    }
    guard let head = [a.first, b.first].compactMap({ $0 }).min() else { return nil }
    let last = max(counts.0, counts.1)
    let end =
      a.delta == b.delta ? min(last, max(a.end(count: counts.0), b.end(count: counts.1))) : last
    return head < end ? .items([head..<end]) : nil
  }
}

/// 対を揃える仕事の、面の側——どこが変わったかを記録し、並びを置き直すときに引き継ぐ範囲を決め、確定で 2 面の並びを揃える。
extension MetalTextSurface {
  /// 折り返す字の量——本文と、今の並びの差し込んだ行が指す出どころの行の、UTF-8 のバイト数の合計（本文が無ければ 0）。
  var wrapBytes: Int { (currentContent?.text.utf8Length ?? 0) + insertedBytesTotal }

  /// 面自身の編集で、行の折り返しを待つ行 `unwrapped` ができた（`RowLayout.shift` の直後。`before` は編集の前の行の数）。
  /// どのまとまりも行の数を変えなければ、その行の項目を、変えるまとまりが在れば（間の項目の番号がずれる）、編集した行から
  /// 上と下の変わっていない項目の数を数える。
  func noteEdited(_ unwrapped: RowLayout.Unwrapped, linesBefore before: Int) {
    guard partner != nil, let lines = rows.wrapping?.lines.lineCount,
      let first = unwrapped.lines.first, let last = unwrapped.lines.last
    else { return }
    let count = rows.itemCount
    guard unwrapped.shiftsLines else {
      for range in unwrapped.lines {
        transaction?.unpaired.note(
          rows.itemIndex(ofLine: range.lowerBound)..<rows.itemIndex(ofLine: range.upperBound),
          count: count)
      }
      return
    }
    transaction?.unpaired.note(
      head: rows.itemIndex(ofLine: first.lowerBound),
      tail: count - rows.itemIndex(ofLine: last.upperBound), before: count - (lines - before),
      count: count)
  }

  /// 並びを、差し込みの列 `new` に置き直すときに、今の並びから引き継げる範囲——差し込んだ行（塊をまたいで上から）の
  /// うち、境も指す出どころと行も変わらない先頭と末尾の数と、項目の列の、変わっていない先頭と末尾の数。何も指さない行
  /// （詰め物）は互いに区別が無く、先頭と末尾の分け方が 1 つに決まらないことがある——そのときは、相手の面の、変わった
  /// いちばん上の項目の所で分ける（相手の行の高さを持つ詰め物が、その行に付いたまま残る）。出どころごとの一致判定
  /// （`sameSources[source]`）が偽の行は一致とみなさない。差し込んだ行が、数も、指す出どころと行の順も同じなら（境が
  /// 違っても）、全部を引き継ぐ——折り返しは、指す出どころと行と、その行の中への差し込みで決まるので、差し込みの変わった行だけは
  /// 計算し直す（→ `rewrapInsertedCharacters`）。項目の列の数は、相手を持つ面でだけ数える（対を揃え直す範囲にだけ使う）。
  func keptInserted(placing new: [RowInsertion], lineCount: Int, sameSources: [Bool])
    -> KeptInserted
  {
    var counts = (rows.insertedCount, 0)
    for insertion in new {
      if case .lines(let lines) = insertion.content { counts.1 += lines.count }
    }
    let items = (lineCount + counts.0, lineCount + counts.1)
    let shorter = min(counts.0, counts.1)
    let old = LaidBlocks(boundaries: rows.boundaries, contents: rows.contents)
    let placed = PlacedBlocks(insertions: new)
    var longest = (
      head: commonInserted(old, placed, step: 1, limit: shorter, sameSources: sameSources), tail: 0
    )
    let same = counts.0 == counts.1
    // 数も、境も、指す行も同じなら、項目の列は何も変わらない——先頭から数えても、末尾から数えても、全部が変わっていない。
    if same, longest.head == counts.0 {
      return KeptInserted(
        lines: .whole, itemHead: items.0, itemTail: items.0, itemsBefore: items.0, items: items.1)
    }
    let isWhole = same && holdsInsertedLines(new, sameSources: sameSources)
    guard rows.wrapping != nil, partner != nil || !isWhole else {
      return KeptInserted(
        lines: isWhole ? .whole : .ends(head: 0, tail: 0), itemHead: 0, itemTail: 0,
        itemsBefore: items.0, items: items.1)
    }
    // 数が違えば、先頭からの突き合わせが短い方の全部に届いていても、末尾からも読む——増減した行（詰め物）をどこで
    // 分けるかを、末尾からの数で決める。
    longest.tail = commonInserted(old, placed, step: -1, limit: shorter, sameSources: sameSources)
    var head = longest.head
    if longest.head + longest.tail > shorter, let first = partner?.transaction?.unpaired.first {
      head = min(longest.head, max(shorter - longest.tail, Self.insertedCount(before: first, new)))
    }
    let tail = min(longest.tail, shorter - head)
    guard partner != nil else {
      return KeptInserted(
        lines: isWhole ? .whole : .ends(head: head, tail: tail), itemHead: 0, itemTail: 0,
        itemsBefore: items.0, items: items.1)
    }
    let above = min(
      rows.boundary(ofInserted: head) ?? lineCount, Self.boundary(of: head, new) ?? lineCount)
    let below = max(
      rows.boundary(ofInserted: counts.0 - tail - 1) ?? 0,
      Self.boundary(of: counts.1 - tail - 1, new) ?? 0)
    let itemHead = head + above
    return KeptInserted(
      lines: isWhole ? .whole : .ends(head: head, tail: tail), itemHead: itemHead,
      itemTail: max(0, min(tail + lineCount - below, min(items.0, items.1) - itemHead)),
      itemsBefore: items.0, items: items.1)
  }

  /// 差し込みの列 `insertions` の、上から `index` 番目の差し込んだ行の境（その行が無ければ nil）。
  private static func boundary(of index: Int, _ insertions: [RowInsertion]) -> Int? {
    guard index >= 0 else { return nil }
    var before = 0
    for insertion in insertions {
      guard case .lines(let lines) = insertion.content else { continue }
      if index < before + lines.count { return insertion.line }
      before += lines.count
    }
    return nil
  }

  /// 差し込みの列 `insertions` の差し込んだ行のうち、項目の番号が `item` より小さいものの数。
  private static func insertedCount(before item: Int, _ insertions: [RowInsertion]) -> Int {
    var before = 0
    for insertion in insertions {
      guard case .lines(let lines) = insertion.content else { continue }
      if insertion.line + before >= item { return before }
      if insertion.line + before + lines.count > item { return item - insertion.line }
      before += lines.count
    }
    return before
  }

  /// 今の差し込んだ行が `insertions` の差し込んだ行と同じ出どころと行を、同じ順に指すか（塊の割れ方と、行の型・印の組・
  /// 上書き・番号有無は問わない——差し込んだ行の折り返しは、指す出どころと行と、その行の中への差し込みで決まり、差し込みの
  /// 変わった行は `rewrapInsertedCharacters` が計算し直す）。
  private func holdsInsertedLines(_ insertions: [RowInsertion], sameSources: [Bool]) -> Bool {
    let contents = rows.contents
    var block = 0
    var offset = 0
    var count = 0
    for insertion in insertions {
      guard case .lines(let lines) = insertion.content else { continue }
      for line in lines {
        while block < contents.count {
          if case .lines(let laid) = contents[block], offset < laid.count { break }
          block += 1
          offset = 0
        }
        guard block < contents.count, case .lines(let laid) = contents[block] else {
          return false
        }
        let oldRef = laid[offset].line.map {
          RowLayout.InsertedRef(source: laid[offset].source, line: $0)
        }
        let newRef = line.line.map { RowLayout.InsertedRef(source: line.source, line: $0) }
        guard insertedMatches(oldRef, newRef, sameSources: sameSources) else { return false }
        offset += 1
        count += 1
      }
    }
    return count == rows.insertedCount
  }

  /// 確定で、相手の面 `other` と、対の項目の高さを揃える。`changes` は 2 面の、取引の中の変化
  /// （取引の無い面は、変化なし）。
  func pair(with other: MetalTextSurface, changes: (Unpaired, Unpaired)) {
    guard
      let span = Unpaired.span(
        changes.0, changes.1, counts: (rows.itemCount, other.rows.itemCount))
    else { return }
    RowLayout.pair(&rows, &other.rows, span)
  }
}

/// 並びを置き直すときに引き継ぐ範囲（→ `MetalTextSurface.keptInserted`）。
struct KeptInserted {
  /// 差し込んだ行の木から引き継ぐ行。
  enum Lines: Equatable {
    /// 全部（置き直す前と後で、数も、指す行の順も同じ。境は違ってよい）。
    case whole
    /// 先頭の `head` 行と末尾の `tail` 行。
    case ends(head: Int, tail: Int)
  }

  var lines: Lines
  /// 項目の列の、変わっていない先頭と末尾の数（項目の列が何も変わらなければ、どちらも全部）と、置き直す前と後の項目の数。
  var itemHead: Int
  var itemTail: Int
  var itemsBefore: Int
  var items: Int
}

/// 差し込みの塊の列——塊 `index` の境と、差し込んだ行の列（行の塊でなければ nil）。
private protocol InsertedBlocks {
  var count: Int { get }
  func lines(at index: Int) -> (boundary: Int, lines: [InsertedLine])?
}

/// 今の並びの塊の列。
private struct LaidBlocks: InsertedBlocks {
  let boundaries: [Int]
  let contents: [RowLayout.Content]

  var count: Int { boundaries.count }

  func lines(at index: Int) -> (boundary: Int, lines: [InsertedLine])? {
    if case .lines(let lines) = contents[index] { return (boundaries[index], lines) }
    return nil
  }
}

/// 置き直す差し込みの列。
private struct PlacedBlocks: InsertedBlocks {
  let insertions: [RowInsertion]

  var count: Int { insertions.count }

  func lines(at index: Int) -> (boundary: Int, lines: [InsertedLine])? {
    if case .lines(let lines) = insertions[index].content { return (insertions[index].line, lines) }
    return nil
  }
}

/// 差し込んだ行を、塊をまたいで前から（`step` が −1 なら後ろから）読む口。塊の列は、塊を移るときだけ引く。
private struct InsertedReader<Blocks: InsertedBlocks> {
  private let blocks: Blocks
  private let step: Int
  private var index: Int
  private var lines: [InsertedLine] = []
  /// 今の塊の境と、その塊のまだ読んでいない行の範囲。
  private(set) var boundary = 0
  private(set) var unread = 0..<0

  init(_ blocks: Blocks, step: Int) {
    (self.blocks, self.step) = (blocks, step)
    index = step > 0 ? -1 : blocks.count
  }

  /// まだ読んでいない行を持つ塊まで進む（尽きたら false）。
  mutating func load() -> Bool {
    while unread.isEmpty {
      index += step
      guard index >= 0, index < blocks.count else { return false }
      guard let found = blocks.lines(at: index) else { continue }
      (boundary, lines, unread) = (found.boundary, found.lines, found.lines.indices)
    }
    return true
  }

  /// 読む向きに `offset` 行先の行が指す出どころの添字と行（詰め物は nil）。
  func target(_ offset: Int) -> RowLayout.InsertedRef? {
    let item = lines[step > 0 ? unread.lowerBound + offset : unread.upperBound - 1 - offset]
    return item.line.map { RowLayout.InsertedRef(source: item.source, line: $0) }
  }

  /// 読む向きに `count` 行進む。
  mutating func advance(_ count: Int) {
    unread =
      step > 0
      ? (unread.lowerBound + count)..<unread.upperBound
      : unread.lowerBound..<(unread.upperBound - count)
  }
}

/// 2 つの差し込んだ行の参照が、同じ出どころ（`sameSources[source]` が真）の同じ行か、両方詰め物か。
private func insertedMatches(
  _ a: RowLayout.InsertedRef?, _ b: RowLayout.InsertedRef?, sameSources: [Bool]
) -> Bool {
  guard a == b else { return false }
  guard let a else { return true }
  return a.source < sameSources.count && sameSources[a.source]
}

/// 2 つの塊の列の差し込んだ行が、読む向き（`step` が 1 なら先頭から、−1 なら末尾から）に続けて同じ（境と指す出どころと行）数
/// （`limit` まで）。塊ごとに、行を続けて比べる。
private func commonInserted<A: InsertedBlocks, B: InsertedBlocks>(
  _ a: A, _ b: B, step: Int, limit: Int, sameSources: [Bool]
) -> Int {
  var (x, y, count) = (InsertedReader(a, step: step), InsertedReader(b, step: step), 0)
  while count < limit, x.load(), y.load(), x.boundary == y.boundary {
    let length = min(x.unread.count, y.unread.count, limit - count)
    var same = 0
    while same < length, insertedMatches(x.target(same), y.target(same), sameSources: sameSources) {
      same += 1
    }
    count += same
    guard same == length else { break }
    x.advance(same)
    y.advance(same)
  }
  return count
}
