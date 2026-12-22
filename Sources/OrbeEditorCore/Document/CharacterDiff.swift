/// 行の中の字の差分。語を単位に比べ、変わった字の範囲を、読める大きさに整えて返す。
enum CharacterDiff {
  /// 書き換え前の行 `old` と後の行 `new` の、変わった字の範囲。`runs` は両側で一致する語（→ `SequenceDiff`）、`oldLine`・
  /// `newLine` は行の字。
  static func changes(
    _ runs: [SequenceDiff.Run], old: LineTokens, new: LineTokens, oldLine: LineDiff.Line,
    newLine: LineDiff.Line
  ) -> [CharacterChange] {
    var changes = joined(TokenChange.between(runs, old: old, new: new), old: old, new: new)
    shift(&changes, old: old, new: new)
    return changes.map { characters($0, old: old, new: new, oldLine: oldLine, newLine: newLine) }
  }

  /// 変わった語の範囲の組。
  private struct TokenChange {
    var old: Range<Int>
    var new: Range<Int>

    var isRewrite: Bool { !old.isEmpty && !new.isEmpty }

    /// 一致する語の並びの間に残る語。
    static func between(
      _ runs: [SequenceDiff.Run], old: LineTokens, new: LineTokens
    ) -> [TokenChange] {
      var changes: [TokenChange] = []
      var (oldNext, newNext) = (0, 0)
      let end = SequenceDiff.Run(old: old.count, new: new.count, count: 0)
      for run in runs + [end] {
        if run.old > oldNext || run.new > newNext {
          changes.append(TokenChange(old: oldNext..<run.old, new: newNext..<run.new))
        }
        (oldNext, newNext) = (run.old + run.count, run.new + run.count)
      }
      return changes
    }
  }

  /// 変更に挟まれた短い一致を変更に含めて、色の断片を減らす。前後の変更の片方でも書き換えで、一致が前後の
  /// どちらの変更より長くなく、3 字以上の英字の語を含まないときだけ含める。
  private static func joined(
    _ changes: [TokenChange], old: LineTokens, new: LineTokens
  ) -> [TokenChange] {
    let length = { (change: TokenChange) in max(old.length(change.old), new.length(change.new)) }
    var result: [TokenChange] = []
    for change in changes {
      if let last = result.last, last.isRewrite || change.isRewrite {
        let gap = last.old.upperBound..<change.old.lowerBound
        if old.length(gap) <= min(length(last), length(change)),
          !gap.contains(where: { old.kinds[$0] == .letters && old.length($0..<($0 + 1)) > 2 })
        {
          result[result.count - 1] = TokenChange(
            old: last.old.lowerBound..<change.old.upperBound,
            new: last.new.lowerBound..<change.new.upperBound)
          continue
        }
      }
      result.append(change)
    }
    return result
  }

  /// 追加だけ・削除だけの範囲は、前後に同じ語がある分だけずらせる。行頭の字下げの中なら後ろ（字下げの次の字の
  /// 直前）へ、それ以外は前へ寄せる。
  private static func shift(_ changes: inout [TokenChange], old: LineTokens, new: LineTokens) {
    for index in changes.indices where !changes[index].isRewrite {
      let isAddition = changes[index].old.isEmpty
      let side = isAddition ? \TokenChange.new : \TokenChange.old
      let tokens = isAddition ? new : old
      let range = changes[index][keyPath: side]
      let lower = index > 0 ? changes[index - 1][keyPath: side].upperBound : 0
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

  /// 語の範囲を字の範囲にする。1 語どうしの書き換えで、片方がもう片方に字を足しただけなら、足した字だけにする。数字は、桁の
  /// 一部だけが変わったようには見せない。
  private static func characters(
    _ change: TokenChange, old: LineTokens, new: LineTokens, oldLine: LineDiff.Line,
    newLine: LineDiff.Line
  ) -> CharacterChange {
    let whole = CharacterChange(old: old.columns(change.old), new: new.columns(change.new))
    guard change.old.count == 1, change.new.count == 1,
      old.kinds[change.old.lowerBound] == .letters, new.kinds[change.new.lowerBound] == .letters
    else { return whole }
    let before = oldLine[whole.old.shifted(by: oldLine.startIndex)]
    let after = newLine[whole.new.shifted(by: newLine.startIndex)]
    let shorter = min(before.count, after.count)
    let prefix = zip(before, after).prefix { $0 == $1 }.count
    let suffix = min(
      shorter - prefix, zip(before.reversed(), after.reversed()).prefix { $0 == $1 }.count)
    guard prefix + suffix == shorter else { return whole }
    return CharacterChange(
      old: (whole.old.lowerBound + prefix)..<(whole.old.upperBound - suffix),
      new: (whole.new.lowerBound + prefix)..<(whole.new.upperBound - suffix))
  }
}

extension Range<Int> {
  fileprivate func shifted(by offset: Int) -> Range<Int> {
    (lowerBound + offset)..<(upperBound + offset)
  }
}

/// 1 行を割った語の列。英字などの並びは大文字と小文字の切れ目で割り、数字は並びで 1 語、空白・記号・日本語などの字は
/// 1 字で 1 語（サロゲートの対は割らない）。行末の `\r` は画面に出ない字なので数えない。
struct LineTokens {
  enum Kind {
    case space
    case letters
    case other
  }

  /// 語の番号（同じ字の語は同じ番号 → `TokenTable`）。
  private(set) var ids: [Int32] = []
  private(set) var kinds: [Kind] = []
  /// 語の始まりの桁と、最後に行の終わりの桁。
  private var starts: [Int32] = []
  /// 空白を除いた字数。
  private(set) var visibleLength = 0

  init(_ line: LineDiff.Line, _ table: inout TokenTable) {
    let line = line.last == 0x0D ? line.dropLast() : line
    var start = line.startIndex
    while start < line.endIndex {
      let (end, kind) = Self.token(at: start, in: line)
      ids.append(table.id(of: line[start..<end]))
      kinds.append(kind)
      starts.append(Int32(start - line.startIndex))
      if kind != .space { visibleLength += end - start }
      start = end
    }
    starts.append(Int32(line.count))
  }

  var count: Int { ids.count }

  /// 行頭の空白の数。
  var indentation: Int { kinds.firstIndex { $0 != .space } ?? count }

  func columns(_ tokens: Range<Int>) -> Range<Int> {
    Int(starts[tokens.lowerBound])..<Int(starts[tokens.upperBound])
  }

  func length(_ tokens: Range<Int>) -> Int { columns(tokens).count }

  private enum UnitClass {
    case space
    case lower
    case upper
    case digit
    case single

    init(_ unit: UInt16) {
      switch unit {
      case 0x20, 0x09: self = .space
      case 0x61...0x7A: self = .lower
      case 0x41...0x5A: self = .upper
      case 0x30...0x39: self = .digit
      case 0xD7, 0xF7: self = .single
      // ラテン・ギリシャ・キリルなどの、語を空白で区切る文字。
      case 0xC0...0x1FFF: self = LineWords.isCJK(unit) ? .single : .lower
      default: self = .single
      }
    }
  }

  private static func token(at start: Int, in line: LineDiff.Line) -> (end: Int, kind: Kind) {
    let next = start + 1
    let skip = { (unitClass: UnitClass, index: Int) -> Int in
      var index = index
      while index < line.endIndex, UnitClass(line[index]) == unitClass { index += 1 }
      return index
    }
    switch UnitClass(line[start]) {
    case .space: return (next, .space)
    case .digit: return (skip(.digit, next), .other)
    case .lower: return (skip(.lower, next), .letters)
    case .upper:
      let end = skip(.upper, next)
      guard end < line.endIndex, UnitClass(line[end]) == .lower else { return (end, .letters) }
      // 大文字の並びの最後の字は、続く小文字と 1 語になる。
      return (end > next ? end - 1 : skip(.lower, end), .letters)
    case .single:
      let isPair =
        UTF16.isLeadSurrogate(line[start]) && next < line.endIndex
        && UTF16.isTrailSurrogate(line[next])
      return (isPair ? next + 1 : next, .other)
    }
  }
}

/// 語に番号を振る表。1 字の語は字がそのまま番号になる。
struct TokenTable {
  private var numbers: [ArraySlice<UInt16>: Int32] = [:]

  mutating func id(of token: ArraySlice<UInt16>) -> Int32 {
    if token.count == 1 { return Int32(token[token.startIndex]) }
    if let known = numbers[token] { return known }
    let id = Int32(UInt16.max) + 1 + Int32(numbers.count)
    numbers[token] = id
    return id
  }
}

/// 番号の列の差分（Myers）。編集の数ごとに届いた位置を覚え、1 回の前進と 1 回の後戻りで、一致する並びを求める。覚える量は
/// 編集の数の 2 乗で増えるので、短い列か、変更の少ない列に使う（行差分は `LineDiff`）。
struct SequenceDiff {
  /// 両側で続けて一致する並び。
  struct Run {
    let old: Int
    let new: Int
    let count: Int
  }

  /// 編集の数（消えた番号と増えた番号の数の和）の上限。
  static let maximumEdits = 500

  /// 対角線ごとの、届いた最も遠い位置（`maximumEdits + 1` 番目が対角線 0）。
  private var reach = [Int32](repeating: 0, count: 2 * maximumEdits + 3)
  /// 編集の数ごとの、届いた位置（d のときは、対角線 −d から d まで 1 つおきに d + 1 個。d の昇順）。
  private var trace: [Int32] = []

  /// 一致する並び（昇順。間に挟まる番号が、消えた番号と増えた番号）。編集の数が上限を越えれば nil。
  mutating func runs(_ old: [Int32], _ new: [Int32]) -> [Run]? {
    let shorter = min(old.count, new.count)
    guard max(old.count, new.count) - shorter <= Self.maximumEdits else { return nil }
    var prefix = 0
    while prefix < shorter, old[prefix] == new[prefix] { prefix += 1 }
    var suffix = 0
    while suffix < shorter - prefix,
      old[old.count - 1 - suffix] == new[new.count - 1 - suffix]
    {
      suffix += 1
    }
    var runs = prefix > 0 ? [Run(old: 0, new: 0, count: prefix)] : []
    if prefix + suffix < shorter {
      let (oldEnd, newEnd) = (old.count - suffix, new.count - suffix)
      guard
        let middle = middleRuns(old[prefix..<oldEnd], new[prefix..<newEnd])
      else { return nil }
      runs += middle
    }
    if suffix > 0 {
      runs.append(Run(old: old.count - suffix, new: new.count - suffix, count: suffix))
    }
    return runs
  }

  /// 両側とも空でない残りの、一致する並び。位置は元の列の添字で返す。
  private mutating func middleRuns(_ old: ArraySlice<Int32>, _ new: ArraySlice<Int32>) -> [Run]? {
    guard let edits = Self.advance(old, new, reach: &reach, trace: &trace) else { return nil }
    var runs: [Run] = []
    var (x, y) = (old.count, new.count)
    for d in stride(from: edits, through: 0, by: -1) {
      let k = x - y
      var start = 0
      var previous = (x: 0, y: 0)
      if d > 0 {
        let isAddition =
          k == -d || (k != d && reached(k - 1, after: d - 1) < reached(k + 1, after: d - 1))
        let diagonal = isAddition ? k + 1 : k - 1
        previous.x = reached(diagonal, after: d - 1)
        previous.y = previous.x - diagonal
        start = isAddition ? previous.x : previous.x + 1
      }
      if x > start {
        runs.append(
          Run(old: old.startIndex + start, new: new.startIndex + start - k, count: x - start))
      }
      (x, y) = previous
    }
    return runs.reversed()
  }

  /// 編集の数が `edits` のときに、対角線 `diagonal` で届いた最も遠い位置。
  private func reached(_ diagonal: Int, after edits: Int) -> Int {
    Int(trace[edits * (edits + 1) / 2 + (diagonal + edits) / 2])
  }

  /// 編集の数を 1 ずつ増やしながら両方の列の終わりまで進め、届いた編集の数を返す。上限までに届かなければ nil。
  private static func advance(
    _ old: ArraySlice<Int32>, _ new: ArraySlice<Int32>, reach: inout [Int32], trace: inout [Int32]
  ) -> Int? {
    let bound = min(maximumEdits, old.count + new.count)
    let center = maximumEdits + 1
    reach[center + 1] = 0
    trace.removeAll(keepingCapacity: true)
    return old.withUnsafeBufferPointer { old in
      new.withUnsafeBufferPointer { new in
        reach.withUnsafeMutableBufferPointer { reach in
          for d in 0...bound {
            for k in stride(from: center - d, through: center + d, by: 2) {
              let (below, above) = (reach[k - 1], reach[k + 1])
              let isAddition = k == center - d || (k != center + d && below < above)
              var x = Int(isAddition ? above : below + 1)
              var y = x - (k - center)
              while x < old.count, y < new.count, old[x] == new[y] {
                x += 1
                y += 1
              }
              reach[k] = Int32(x)
              trace.append(Int32(x))
              if x >= old.count, y >= new.count { return d }
            }
          }
          return nil
        }
      }
    }
  }
}
