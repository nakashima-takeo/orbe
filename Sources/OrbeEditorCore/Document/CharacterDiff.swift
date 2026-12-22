/// 行の中の字の差分。語を単位に比べ、変わった字の範囲を、読める大きさに整えて返す。
struct CharacterDiff {
  private let old: LineTokens
  private let new: LineTokens
  private var changes: [Change] = []

  /// 書き換え前の行 `old` と後の行 `new` の差分。`runs` は両側で一致する語の並び。
  init(_ runs: [SequenceDiff.Run], old: LineTokens, new: LineTokens) {
    (self.old, self.new) = (old, new)
    var (oldNext, newNext) = (0, 0)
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

  /// 変わった字の範囲。
  func characterChanges() -> [CharacterChange] {
    var changes = joined()
    shift(&changes)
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

  /// 追加だけ・削除だけの範囲は、前後に同じ語がある分だけずらせる。行頭の字下げの中なら後ろ（字下げの次の字の
  /// 直前）へ、それ以外は前へ寄せる（字下げの中までは寄せない）。
  private func shift(_ changes: inout [Change]) {
    for index in changes.indices where changes[index].old.isEmpty || changes[index].new.isEmpty {
      let isAddition = changes[index].old.isEmpty
      let side = isAddition ? \Change.new : \Change.old
      let tokens = isAddition ? new : old
      let range = changes[index][keyPath: side]
      let isInIndentation = range.upperBound <= tokens.indentation
      let lower = max(
        index > 0 ? changes[index - 1][keyPath: side].upperBound : 0,
        isInIndentation ? 0 : min(range.lowerBound, tokens.indentation))
      let upper =
        index + 1 < changes.count ? changes[index + 1][keyPath: side].lowerBound : tokens.count
      let indentation = min(upper, tokens.indentation)
      var offset = 0
      while range.lowerBound + offset > lower,
        tokens.ids[range.lowerBound + offset - 1] == tokens.ids[range.upperBound + offset - 1]
      {
        offset -= 1
      }
      while range.upperBound + offset < indentation,
        tokens.ids[range.lowerBound + offset] == tokens.ids[range.upperBound + offset]
      {
        offset += 1
      }
      changes[index].old = changes[index].old.shifted(by: offset)
      changes[index].new = changes[index].new.shifted(by: offset)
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

extension Range<Int> {
  fileprivate func shifted(by offset: Int) -> Range<Int> {
    (lowerBound + offset)..<(upperBound + offset)
  }
}
