/// 書き換えの区間の中で、書き換え前の行と後の行を対にする純関数。本文だけで決まり、機械の速さや前の結果に依らない。
///
/// 上限はどれも、比べる量の数で切る。時間で切ると、機械の負荷で画面の色が付いたり消えたりする。
enum LinePairing {
  /// 変わった行の字数（両側の和、UTF-16）の上限。越えれば対を求めない。
  static let maximumUnits = 500_000
  /// 変わった行の数（両側の和）の上限。越えれば対を求めない。
  static let maximumLines = 10_000

  /// 行差分の区間 `hunks` の中の行の対。`old`・`new` は、行差分が割った両側の行。
  static func pairs(
    _ hunks: [LineHunk], old: [LineDiff.Line], new: [LineDiff.Line]
  ) -> LinePairs {
    guard isWithinLimits(hunks, old: old, new: new) else { return LinePairs() }
    var result = LinePairs()
    var table = TokenTable()
    var difference = SequenceDiff()
    for hunk in hunks where hunk.oldCount > 0 && hunk.newCount > 0 {
      let oldTokens = hunk.oldLines.map { LineTokens(old[$0], &table) }
      let newTokens = hunk.newLines.map { LineTokens(new[$0], &table) }
      for match in matches(oldTokens, newTokens, &difference) {
        let (before, after) = (oldTokens[match.old], newTokens[match.new])
        guard let runs = difference.runs(before.ids, after.ids),
          isSimilar(common: before.visibleLength(of: runs), before, after)
        else { continue }
        let pair = LinePair(
          old: hunk.oldLines.lowerBound + match.old, new: hunk.newLines.lowerBound + match.new)
        result.append(
          pair,
          CharacterDiff.changes(
            runs, old: before, new: after, oldLine: old[pair.old], newLine: new[pair.new]))
      }
    }
    return result
  }

  private static func isWithinLimits(
    _ hunks: [LineHunk], old: [LineDiff.Line], new: [LineDiff.Line]
  ) -> Bool {
    guard hunks.reduce(0, { $0 + $1.oldCount + $1.newCount }) <= maximumLines else { return false }
    var units = 0
    for hunk in hunks {
      for line in hunk.oldLines { units += old[line].count }
      for line in hunk.newLines { units += new[line].count }
    }
    return units <= maximumUnits
  }

  /// 対の候補（区間の中の行の添字）。
  private typealias Match = (old: Int, new: Int)

  /// 空白を除けば同じ行を先に結び、その間ごとに、似ている行を結ぶ。
  private static func matches(
    _ old: [LineTokens], _ new: [LineTokens], _ difference: inout SequenceDiff
  ) -> [Match] {
    var result: [Match] = []
    var next: Match = (0, 0)
    let end: Match = (old.count, new.count)
    for anchor in sameExceptSpaces(old, new, &difference) + [end] {
      result += similarLines(old[next.old..<anchor.old], new[next.new..<anchor.new])
      if anchor.old < end.old { result.append(anchor) }
      next = (anchor.old + 1, anchor.new + 1)
    }
    return result
  }

  /// 空白を除けば同じ行の組（空白だけの行は除く）。差分の編集の数が上限を越える区間では、組を作らない。
  private static func sameExceptSpaces(
    _ old: [LineTokens], _ new: [LineTokens], _ difference: inout SequenceDiff
  ) -> [Match] {
    var numbers: [[Int32]: Int32] = [:]
    let number = { (tokens: LineTokens) -> Int32? in
      let visible = zip(tokens.ids, tokens.kinds).lazy.filter { $1 != .space }.map(\.0)
      let key = Array(visible)
      guard !key.isEmpty else { return nil }
      if let known = numbers[key] { return known }
      numbers[key] = Int32(numbers.count)
      return numbers[key]
    }
    let (oldNumbers, newNumbers) = (old.map(number), new.map(number))
    let shared = Set(oldNumbers.compactMap { $0 }).intersection(newNumbers.compactMap { $0 })
    let isShared = { (number: Int32?) in number.map(shared.contains) ?? false }
    let oldLines = old.indices.filter { isShared(oldNumbers[$0]) }
    let newLines = new.indices.filter { isShared(newNumbers[$0]) }
    let runs = difference.runs(
      oldLines.compactMap { oldNumbers[$0] }, newLines.compactMap { newNumbers[$0] })
    return (runs ?? []).flatMap { run in
      (0..<run.count).map { (oldLines[run.old + $0], newLines[run.new + $0]) }
    }
  }
}

/// 似ている行の結び方。
extension LinePairing {
  /// 少ない側の 1 行と比べる、多い側の行の幅の片側（行数の比で対応する位置の行の前後にこの数ずつ）。
  private static let reach = 25
  /// 両側の行の数の積がこれ以下なら、全部の組を比べる。
  private static let maximumWholeProduct = 2_500

  /// 共通の字数 `common`（空白を除く）が、対にする基準——両側の字数の平均の 6 割——に届くか。
  private static func isSimilar(common: Int, _ old: LineTokens, _ new: LineTokens) -> Bool {
    2 * common * 10 >= 6 * (old.visibleLength + new.visibleLength)
  }

  /// 順序を保って、似ている度合いの合計が最大になる組。度合いは語の並びを問わずに測る（並びを保った度合いは、組が決まって
  /// から `pairs` が確かめる）。幅は行の少ない側の行ごとに決めるので、変更を逆向きに見ても比べる組は変わらない。
  private static func similarLines(
    _ old: ArraySlice<LineTokens>, _ new: ArraySlice<LineTokens>
  ) -> [Match] {
    guard !old.isEmpty, !new.isEmpty else { return [] }
    let (oldStart, newStart) = (old.startIndex, new.startIndex)
    let oldBags = old.map(TokenBag.init)
    let newBags = new.map(TokenBag.init)
    if old.count > new.count {
      return bestMatches(newBags, oldBags).map { (oldStart + $0.many, newStart + $0.few) }
    }
    return bestMatches(oldBags, newBags).map { (oldStart + $0.few, newStart + $0.many) }
  }

  /// 少ない側 `few` と多い側 `many` の組。`totals` は、少ない側の行以降と多い側の行以降で作れる合計の最大（行ごとに、比べる
  /// 幅の分だけ持つ）。
  private static func bestMatches(
    _ few: [TokenBag], _ many: [TokenBag]
  ) -> [(few: Int, many: Int)] {
    let isWhole = few.count * many.count <= maximumWholeProduct
    let windows = few.indices.map { row -> Range<Int> in
      guard !isWhole else { return 0..<many.count }
      let center = row * many.count / few.count
      return max(0, center - reach)..<min(many.count, center + reach + 1)
    }
    var starts = [0]
    for window in windows { starts.append(starts[starts.count - 1] + window.count) }
    var similarities = [Int32](repeating: 0, count: starts[few.count])
    var totals = similarities
    let total = { (totals: [Int32], row: Int, column: Int) -> Int32 in
      guard row < windows.count, column < windows[row].upperBound else { return 0 }
      return totals[starts[row] + max(0, column - windows[row].lowerBound)]
    }
    for row in few.indices.reversed() {
      let window = windows[row]
      for column in window.reversed() {
        let index = starts[row] + column - window.lowerBound
        let similarity = few[row].similarity(to: many[column])
        var best = max(total(totals, row + 1, column), total(totals, row, column + 1))
        if similarity > 0 { best = max(best, total(totals, row + 1, column + 1) + similarity) }
        similarities[index] = similarity
        totals[index] = best
      }
    }
    var result: [(few: Int, many: Int)] = []
    var (row, column) = (0, 0)
    while row < few.count {
      let window = windows[row]
      column = max(column, window.lowerBound)
      guard column < window.upperBound else {
        row += 1
        continue
      }
      let index = starts[row] + column - window.lowerBound
      let similarity = similarities[index]
      if similarity > 0, totals[index] == total(totals, row + 1, column + 1) + similarity {
        result.append((row, column))
        (row, column) = (row + 1, column + 1)
      } else if total(totals, row + 1, column) == totals[index] {
        row += 1
      } else {
        column += 1
      }
    }
    return result
  }

  /// 1 行の語を番号順に並べ、同じ語をまとめたもの（空白は除く）。
  private struct TokenBag {
    private var entries: [(id: Int32, length: Int32)] = []
    private let length: Int

    init(_ tokens: LineTokens) {
      length = tokens.visibleLength
      let visible = (0..<tokens.count).filter { tokens.kinds[$0] != .space }
      let sorted = visible.map { (tokens.ids[$0], Int32(tokens.length($0..<($0 + 1)))) }
        .sorted { $0.0 < $1.0 }
      for (id, length) in sorted {
        if entries.last?.id == id {
          entries[entries.count - 1].length += length
        } else {
          entries.append((id, length))
        }
      }
    }

    /// 似ている度合い（0…65,536。対にする基準に届かなければ 0）。空白だけの行どうしは基準ちょうどとみなし、字のある行の
    /// 対を優先する。
    func similarity(to other: TokenBag) -> Int32 {
      let sum = length + other.length
      let score = { (common: Int) in Int32(2 * common * 65_536 / sum) }
      let isEnough = { (common: Int) in 2 * common * 10 >= 6 * sum }
      guard sum > 0 else { return 65_536 * 6 / 10 }
      // 長さの差だけで基準に届かない組は、語を比べない。
      guard isEnough(min(length, other.length)) else { return 0 }
      var common: Int32 = 0
      var (index, otherIndex) = (0, 0)
      while index < entries.count, otherIndex < other.entries.count {
        let (entry, otherEntry) = (entries[index], other.entries[otherIndex])
        if entry.id == otherEntry.id { common += min(entry.length, otherEntry.length) }
        if entry.id <= otherEntry.id { index += 1 }
        if otherEntry.id <= entry.id { otherIndex += 1 }
      }
      return isEnough(Int(common)) ? score(Int(common)) : 0
    }
  }
}

extension LineTokens {
  /// 一致する並び `runs`（自分が古い側）の、空白を除いた字数。
  fileprivate func visibleLength(of runs: [SequenceDiff.Run]) -> Int {
    var length = visibleLength
    var next = 0
    let end = SequenceDiff.Run(old: count, new: 0, count: 0)
    for run in runs + [end] {
      for token in next..<run.old where kinds[token] != .space {
        length -= self.length(token..<(token + 1))
      }
      next = run.old + run.count
    }
    return length
  }
}
