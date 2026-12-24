/// 行の中の字の差分。語を単位に比べ、変わった字の範囲を、読める大きさに整えて返す。
/// 字下げは字下げと、本文（字下げの後）は本文と比べる。1 つの列として比べると、字下げの空白が本文の語の間の空白と一致し、
/// 変わっていない語の対応が外れる。
struct CharacterDiff {
  private let old: LineTokens
  private let new: LineTokens
  /// 字下げの変更（変わらなければ空）。
  private let indentation: Change
  /// 本文の変更。
  private var changes: [Change] = []

  /// 書き換え前の行 `old` と後の行 `new` の差分。字下げと本文の編集の数の和が `SequenceDiff.maximumEdits` を越えれば nil。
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

  /// 変更——変わった語の範囲の組。
  private struct Change {
    var old: Range<Int>
    var new: Range<Int>
    /// 範囲の最初の語の先頭と最後の語の末尾に、変わらずに残る字の数（字を足しただけの語でなければ 0）。
    var prefix = 0
    var suffix = 0

    var isEmpty: Bool { old.isEmpty && new.isEmpty }
    var keepsCharacters: Bool { prefix + suffix > 0 }
  }

  /// 両側の字下げの、前後に同じ空白を残した変更。前後のどちらに寄せても同じ変更になる範囲は、字下げの終わりへ寄せる。
  private static func indentationChange(_ old: LineTokens, _ new: LineTokens) -> Change {
    let (before, after) = (old.ids.prefix(old.indentation), new.ids.prefix(new.indentation))
    let prefix = zip(before, after).prefix { $0 == $1 }.count
    let suffix = zip(before.dropFirst(prefix).reversed(), after.dropFirst(prefix).reversed())
      .prefix { $0 == $1 }.count
    return Change(
      old: prefix..<(before.count - suffix), new: prefix..<(after.count - suffix))
  }

  /// 一致する語の間に残った語 `rest` を、字を足しただけの語の組と、その間の残りに分けて足す。組は、順序を保って、残る字の数の
  /// 合計が最大になるように選ぶ。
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

  /// 両側に残る字の数（空白を除く）。一致する語の字と、字を足しただけの語の、足す前からある字。
  var commonLength: Int {
    changes.reduce(old.visibleLength) {
      $0 - old.visibleLength(of: $1.old) + $1.prefix + $1.suffix
    }
  }

  /// 字を足しただけか、行末の語を残して字を消しただけか（空白は数えない。両側に残る字が無ければ偽）。
  /// 行を消して打ち直す途中の行は、字を消しただけの形になりやすい。行末の語を見ないと、打つうちに対が何度も付いたり
  /// 外れたりする。
  var isAdditionOrInnerRemoval: Bool {
    let common = commonLength
    guard common > 0 else { return false }
    return common == old.visibleLength
      || common == new.visibleLength && old.lastVisibleID == new.lastVisibleID
  }

  /// 変わった字の範囲。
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

  /// 変更に挟まれた短い一致を変更に含めて、色の断片を減らす。
  private func joined() -> [Change] {
    var result: [Change] = []
    for change in changes {
      if let last = result.last, isJoined(last, change) {
        // 残った字の片側を変更に含めた語は、もう片側も変更に含める（語の一部だけを、変わらない字に見せない）。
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

  /// 続く 2 つの変更を、間の一致ごと 1 つにするか。片方でも書き換えで、一致がどちらの変更より長くなく、3 字以上の英字の語を
  /// 含まないときだけ。字を足しただけの語は、足した字だけに色を付けるので、一致する語を挟んだ隣とは 1 つにしない（語の中に残る
  /// 字だけが隣との間にあるなら、偶然の一致でありうるので、ほかの一致と同じに扱う）。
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

  /// 追加だけ・削除だけの範囲は、前後に同じ語がある分だけずらしても、同じ変更になる。前の変更とつながる位置が
  /// あればそこに置き（1 つの範囲になる）、無ければひとまとまりに見える位置を選ぶ（→ `RangePlacement`）。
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

  /// 変更の、変わった字の範囲。
  private func characters(_ change: Change) -> CharacterChange {
    let changed = { (columns: Range<Int>) in
      (columns.lowerBound + change.prefix)..<(columns.upperBound - change.suffix)
    }
    return CharacterChange(
      old: changed(old.columns(change.old)), new: changed(new.columns(change.new)))
  }
}

/// ずらしても同じ変更になる範囲の、位置の選び方。
private struct RangePlacement {
  private static let openingBrackets = ids("([{「（『【")
  private static let closingBrackets = ids(")]}」）』】")
  private static let commas = ids(",、")
  private static let periods = ids("。")

  private let tokens: LineTokens
  /// 各語の直前と行の終わりが、引用符（`"` か `` ` ``）の中かどうか。
  private var isQuoted = [false]
  /// 各語の直前と行の終わりの、括弧の深さ。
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

  /// 記号 `characters` の語の番号（1 字の語は字がそのまま番号になる → `TokenTable`）。
  private static func ids(_ characters: String) -> Set<Int32> {
    Set(characters.utf16.map(Int32.init))
  }

  /// `count` 語の範囲を置く、始まりの語。`starts` のどこから始めても同じ変更になるので、足した・消した要素がひとまとまりに
  /// 見える位置を選ぶ。まず、引用符の外から始まり、中で括弧が閉じる位置に絞る（無ければ絞らない）。その中で、(1) 句点の直後から
  /// 句点まで、(2) カンマか読点から始まる、(3) 最も前、の順に、最初に当てはまる位置を採る。
  func start(in starts: ClosedRange<Int>, count: Int) -> Int {
    // 範囲の中の語はずらしても巡回シフトするだけなので、始まりと終わりの深さが同じなら、中の最も浅い深さはどの位置でも同じ。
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
