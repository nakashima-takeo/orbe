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
    var difference = SequenceDiff()
    var similarity = LineSimilarity()
    for hunk in hunks where hunk.oldCount > 0 && hunk.newCount > 0 {
      let (oldLines, newLines) = (old[hunk.oldLines], new[hunk.newLines])
      var table = TokenTable(for: [oldLines, newLines].joined())
      let oldTokens = oldLines.map { LineTokens($0, &table) }
      let newTokens = newLines.map { LineTokens($0, &table) }
      for match in matches(oldTokens, newTokens, &difference, &similarity) {
        let (before, after) = (oldTokens[match.old], newTokens[match.new])
        let pair = LinePair(
          old: hunk.oldLines.lowerBound + match.old, new: hunk.newLines.lowerBound + match.new)
        if match.isSameExceptSpaces {
          result.append(pair, spaceChanges(before, after))
          continue
        }
        guard let runs = difference.runs(before.ids, after.ids) else { continue }
        let changes = CharacterDiff(runs, old: before, new: after)
        guard
          LineSimilarity.isSimilar(
            common: changes.commonLength, total: before.visibleLength + after.visibleLength)
        else { continue }
        result.append(pair, changes.characterChanges())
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
  private struct Match {
    let old: Int
    let new: Int
    let isSameExceptSpaces: Bool
  }

  /// 空白を除けば同じ行を先に対にし、その間ごとに、似ている行を対にする。
  private static func matches(
    _ old: [LineTokens], _ new: [LineTokens], _ difference: inout SequenceDiff,
    _ similarity: inout LineSimilarity
  ) -> [Match] {
    var result: [Match] = []
    var next = (old: 0, new: 0)
    let end = Match(old: old.count, new: new.count, isSameExceptSpaces: false)
    for anchor in sameExceptSpaces(old, new, &difference) + [end] {
      result += similarity.similarLines(old[next.old..<anchor.old], new[next.new..<anchor.new])
        .map { Match(old: $0.old, new: $0.new, isSameExceptSpaces: false) }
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
      let key = tokens.visibleUnits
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
      (0..<run.count).map {
        Match(
          old: oldLines[run.old + $0], new: newLines[run.new + $0], isSameExceptSpaces: true)
      }
    }
  }

  /// 空白を除けば同じ 2 行の、増減した空白の範囲。前後のどちらに寄せても同じ変更になる範囲は、字下げの中なら字下げの終わりへ、
  /// それ以外は前へ寄せる。
  private static func spaceChanges(_ old: LineTokens, _ new: LineTokens) -> [CharacterChange] {
    var result: [CharacterChange] = []
    var next = (old: 0, new: 0)
    for (oldEnd, newEnd) in zip(
      old.visibleColumns + [old.length], new.visibleColumns + [new.length])
    {
      let (before, after) = (old.units(in: next.old..<oldEnd), new.units(in: next.new..<newEnd))
      let shorter = min(before.count, after.count)
      let common = zip(before, after).prefix { $0 == $1 }.count
      let suffix = min(
        next.old == 0 ? shorter - common : shorter,
        zip(before.reversed(), after.reversed()).prefix { $0 == $1 }.count)
      let prefix = min(common, shorter - suffix)
      if prefix + suffix < max(before.count, after.count) {
        result.append(
          CharacterChange(
            old: (next.old + prefix)..<(oldEnd - suffix),
            new: (next.new + prefix)..<(newEnd - suffix)))
      }
      next = (oldEnd + 1, newEnd + 1)
    }
    return result
  }
}
