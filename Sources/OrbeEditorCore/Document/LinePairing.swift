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
        let pair = LinePair(
          old: hunk.oldLines.lowerBound + match.old, new: hunk.newLines.lowerBound + match.new)
        result.append(pair, match.changes)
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
    let changes: [CharacterChange]
  }

  private static func matches(
    _ old: [LineTokens], _ new: [LineTokens], _ difference: inout SequenceDiff,
    _ similarity: inout LineSimilarity
  ) -> [Match] {
    let same = sameExceptSpaces(old, new, &difference)
    let similar = filling(same, old, new) { oldRest, newRest in
      similarity.similarLines(oldRest, newRest).compactMap { row in
        let (before, after) = (old[row.old], new[row.new])
        guard let changes = CharacterDiff(before, after, &difference),
          LineSimilarity.isSimilar(
            common: changes.commonLength, total: before.visibleLength + after.visibleLength)
        else { return nil }
        return Match(old: row.old, new: row.new, changes: changes.characterChanges())
      }
    }
    return filling(similar, old, new) { oldRest, newRest in
      guard oldRest.count == 1, newRest.count == 1 else { return [] }
      let (row, newRow) = (oldRest.startIndex, newRest.startIndex)
      let (before, after) = (old[row], new[newRow])
      guard before.isContained(in: after) || after.isContained(in: before),
        let changes = CharacterDiff(before, after, &difference), changes.isAdditionOrInnerRemoval
      else { return [] }
      return [Match(old: row, new: newRow, changes: changes.characterChanges())]
    }
  }

  private static func filling(
    _ matches: [Match], _ old: [LineTokens], _ new: [LineTokens],
    with rest: (ArraySlice<LineTokens>, ArraySlice<LineTokens>) -> [Match]
  ) -> [Match] {
    var result: [Match] = []
    var next = (old: 0, new: 0)
    for match in matches {
      result += rest(old[next.old..<match.old], new[next.new..<match.new])
      result.append(match)
      next = (match.old + 1, match.new + 1)
    }
    return result + rest(old[next.old...], new[next.new...])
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
        let (row, newRow) = (oldLines[run.old + $0], newLines[run.new + $0])
        return Match(old: row, new: newRow, changes: spaceChanges(old[row], new[newRow]))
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
