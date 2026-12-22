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
        guard
          let runs = match.isSameExceptSpaces
            ? runsAroundSpaces(before, after) : difference.runs(before.ids, after.ids)
        else { continue }
        let changes = CharacterDiff(runs, old: before, new: after)
        guard
          LineSimilarity.isSimilar(
            common: changes.commonLength, total: before.visibleLength + after.visibleLength)
        else { continue }
        result.append(
          LinePair(
            old: hunk.oldLines.lowerBound + match.old, new: hunk.newLines.lowerBound + match.new),
          changes.characterChanges())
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
      (0..<run.count).map {
        Match(
          old: oldLines[run.old + $0], new: newLines[run.new + $0], isSameExceptSpaces: true)
      }
    }
  }

  /// 空白を除けば同じ 2 行の、一致する並び。空白でない語は順に 1 つずつ一致し、その間の空白は前後から揃える。
  private static func runsAroundSpaces(_ old: LineTokens, _ new: LineTokens) -> [SequenceDiff.Run] {
    let words = { (tokens: LineTokens) in
      tokens.kinds.indices.filter { tokens.kinds[$0] != .space } + [tokens.count]
    }
    var runs: [SequenceDiff.Run] = []
    var next = (old: 0, new: 0)
    for (oldWord, newWord) in zip(words(old), words(new)) {
      let (oldSpaces, newSpaces) = (old.ids[next.old..<oldWord], new.ids[next.new..<newWord])
      let shorter = min(oldSpaces.count, newSpaces.count)
      let prefix = zip(oldSpaces, newSpaces).prefix { $0 == $1 }.count
      let suffix = min(
        shorter - prefix, zip(oldSpaces.reversed(), newSpaces.reversed()).prefix { $0 == $1 }.count)
      runs.append(.init(old: next.old, new: next.new, count: prefix))
      next = (min(oldWord + 1, old.count), min(newWord + 1, new.count))
      runs.append(
        .init(old: oldWord - suffix, new: newWord - suffix, count: next.old - oldWord + suffix))
    }
    return runs
  }
}
