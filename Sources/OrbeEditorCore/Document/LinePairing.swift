enum LinePairing {
  static let maximumUnits = 500_000
  static let maximumLines = 10_000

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
        guard let changes = CharacterDiff(before, after, &difference),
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

  private struct Match {
    let old: Int
    let new: Int
    let isSameExceptSpaces: Bool
  }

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
      oldLines.compactMap { oldNumbers[$0] }[...], newLines.compactMap { newNumbers[$0] }[...])
    return (runs ?? []).flatMap { run in
      (0..<run.count).map {
        Match(
          old: oldLines[run.old + $0], new: newLines[run.new + $0], isSameExceptSpaces: true)
      }
    }
  }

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
