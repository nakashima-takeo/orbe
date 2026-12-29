struct CharacterDiff {
  private let old: LineTokens
  private let new: LineTokens
  private let indentation: Change
  private var changes: [Change] = []

  init?(_ old: LineTokens, _ new: LineTokens, _ difference: inout SequenceDiff) {
    (self.old, self.new) = (old, new)
    indentation = Self.indentationChange(old, new)
    guard
      let runs = difference.runs(
        old.ids[old.indentation...], new.ids[new.indentation...],
        limit: SequenceDiff.maximumEdits - indentation.old.count - indentation.new.count)
    else { return nil }
    var (oldNext, newNext) = (old.indentation, new.indentation)
    let end = SequenceDiff.Run(old: old.count, new: new.count, count: 0)
    for run in runs + [end] {
      append(Change(old: oldNext..<run.old, new: newNext..<run.new))
      (oldNext, newNext) = (run.old + run.count, run.new + run.count)
    }
  }

  private struct Change {
    var old: Range<Int>
    var new: Range<Int>
    var prefix = 0
    var suffix = 0

    var isEmpty: Bool { old.isEmpty && new.isEmpty }
    var keepsCharacters: Bool { prefix + suffix > 0 }
  }

  private static func indentationChange(_ old: LineTokens, _ new: LineTokens) -> Change {
    let (before, after) = (old.ids.prefix(old.indentation), new.ids.prefix(new.indentation))
    let prefix = zip(before, after).prefix { $0 == $1 }.count
    let suffix = zip(before.dropFirst(prefix).reversed(), after.dropFirst(prefix).reversed())
      .prefix { $0 == $1 }.count
    return Change(
      old: prefix..<(before.count - suffix), new: prefix..<(after.count - suffix))
  }

  private mutating func append(_ rest: Change) {
    let oldWords = rest.old.filter { old.kinds[$0] == .letters }
    let newWords = rest.new.filter { new.kinds[$0] == .letters }
    var next = rest
    let matches = OrderedMatching.best(oldWords.count, newWords.count) {
      Int32(old.kept(oldWords[$0], in: new, newWords[$1])?.length ?? 0)
    }
    for match in matches {
      let (oldWord, newWord) = (oldWords[match.old], newWords[match.new])
      guard let kept = old.kept(oldWord, in: new, newWord) else { continue }
      appendChanged(Change(old: next.old.lowerBound..<oldWord, new: next.new.lowerBound..<newWord))
      changes.append(
        Change(
          old: oldWord..<(oldWord + 1), new: newWord..<(newWord + 1), prefix: kept.prefix,
          suffix: kept.suffix))
      next.old = (oldWord + 1)..<rest.old.upperBound
      next.new = (newWord + 1)..<rest.new.upperBound
    }
    appendChanged(next)
  }

  private mutating func appendChanged(_ change: Change) {
    if !change.isEmpty { changes.append(change) }
  }

  var commonLength: Int {
    changes.reduce(old.visibleLength) {
      $0 - old.visibleLength(of: $1.old) + $1.prefix + $1.suffix
    }
  }

  var isAdditionOrInnerRemoval: Bool {
    let common = commonLength
    guard common > 0 else { return false }
    return common == old.visibleLength
      || common == new.visibleLength && old.lastVisibleID == new.lastVisibleID
  }

  func characterChanges() -> [CharacterChange] {
    var changes = joined()
    shift(&changes)
    if !indentation.isEmpty { changes.insert(indentation, at: 0) }
    var result: [CharacterChange] = []
    for change in changes.map(characters) {
      if let last = result.last, last.old.upperBound == change.old.lowerBound,
        last.new.upperBound == change.new.lowerBound
      {
        result[result.count - 1].extend(through: change)
      } else {
        result.append(change)
      }
    }
    return result
  }

  private func joined() -> [Change] {
    var result: [Change] = []
    for change in changes {
      if let last = result.last, isJoined(last, change) {
        result[result.count - 1] = Change(
          old: last.old.lowerBound..<change.old.upperBound,
          new: last.new.lowerBound..<change.new.upperBound,
          prefix: last.suffix > 0 && last.old.count == 1 ? 0 : last.prefix,
          suffix: change.prefix > 0 ? 0 : change.suffix)
      } else {
        result.append(change)
      }
    }
    return result
  }

  private func isJoined(_ last: Change, _ next: Change) -> Bool {
    let words = last.old.upperBound..<next.old.lowerBound
    guard words.isEmpty || (!last.keepsCharacters && !next.keepsCharacters) else { return false }
    let (before, after) = (characters(last), characters(next))
    let isRewrite = { (change: CharacterChange) in !change.old.isEmpty && !change.new.isEmpty }
    let length = { (change: CharacterChange) in max(change.old.count, change.new.count) }
    guard isRewrite(before) || isRewrite(after),
      after.old.lowerBound - before.old.upperBound <= min(length(before), length(after))
    else { return false }
    return max(last.suffix, next.prefix) < 3
      && !words.contains { old.kinds[$0] == .letters && old.length($0..<($0 + 1)) >= 3 }
  }

  private func shift(_ changes: inout [Change]) {
    lazy var oldPlacement = RangePlacement(old)
    lazy var newPlacement = RangePlacement(new)
    for index in changes.indices where changes[index].old.isEmpty || changes[index].new.isEmpty {
      let isAddition = changes[index].old.isEmpty
      let side = isAddition ? \Change.new : \Change.old
      let tokens = isAddition ? new : old
      let range = changes[index][keyPath: side]
      let lower =
        index > 0 ? changes[index - 1][keyPath: side].upperBound : tokens.indentation
      let upper =
        index + 1 < changes.count ? changes[index + 1][keyPath: side].lowerBound : tokens.count
      var (first, last) = (range.lowerBound, range.lowerBound)
      while first > lower, tokens.ids[first - 1] == tokens.ids[first + range.count - 1] {
        first -= 1
      }
      while last + range.count < upper, tokens.ids[last] == tokens.ids[last + range.count] {
        last += 1
      }
      let start: Int
      if index > 0, first == lower {
        start = first
      } else {
        let placement = isAddition ? newPlacement : oldPlacement
        start = placement.start(in: first...last, count: range.count)
      }
      changes[index].old = changes[index].old.shifted(by: start - range.lowerBound)
      changes[index].new = changes[index].new.shifted(by: start - range.lowerBound)
    }
  }

  private func characters(_ change: Change) -> CharacterChange {
    let changed = { (columns: Range<Int>) in
      (columns.lowerBound + change.prefix)..<(columns.upperBound - change.suffix)
    }
    return CharacterChange(
      old: changed(old.columns(change.old)), new: changed(new.columns(change.new)))
  }
}

private struct RangePlacement {
  private static let openingBrackets = ids("([{「（『【")
  private static let closingBrackets = ids(")]}」）』】")
  private static let commas = ids(",、")
  private static let periods = ids("。")

  private let tokens: LineTokens
  private var isQuoted = [false]
  private var depths: [Int32] = [0]

  init(_ tokens: LineTokens) {
    self.tokens = tokens
    var isInString = false
    var isInCode = false
    var depth: Int32 = 0
    for id in tokens.ids {
      if id == 0x22 { isInString.toggle() }
      if id == 0x60 { isInCode.toggle() }
      if Self.openingBrackets.contains(id) { depth += 1 }
      if Self.closingBrackets.contains(id) { depth -= 1 }
      isQuoted.append(isInString || isInCode)
      depths.append(depth)
    }
  }

  private static func ids(_ characters: String) -> Set<Int32> {
    Set(characters.utf16.map(Int32.init))
  }

  func start(in starts: ClosedRange<Int>, count: Int) -> Int {
    let shallowest = depths[starts.lowerBound...(starts.lowerBound + count)].min()
    let whole = starts.filter {
      !isQuoted[$0] && depths[$0] == shallowest && depths[$0 + count] == shallowest
    }
    let candidates = whole.isEmpty ? Array(starts) : whole
    let isSentence = { (start: Int) in
      start > 0 && Self.periods.contains(tokens.ids[start - 1])
        && Self.periods.contains(tokens.ids[start + count - 1])
    }
    return candidates.first(where: isSentence)
      ?? candidates.first { Self.commas.contains(tokens.ids[$0]) } ?? candidates[0]
  }
}

extension Range<Int> {
  fileprivate func shifted(by offset: Int) -> Range<Int> {
    (lowerBound + offset)..<(upperBound + offset)
  }
}
