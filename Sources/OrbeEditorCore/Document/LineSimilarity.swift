/// 行どうしの似ている度合い——両側に残る字の数が、両側の字数の平均に占める割合（空白は数えない）。
struct LineSimilarity {
  /// 対にする基準（百分率）。
  private static let similarPercent = 60
  /// 足した字を探すときの、相手の行に同じ語が無い英字の語の数の、両側の積の上限。
  /// 似ている行どうしはそういう語が少ないので、越える組では、一致する語だけを数える。
  private static let maximumWordProduct = 100

  /// 比べる 1 行の、語ごとの数（語の番号で引く）。
  private var counts: [Int32] = []
  /// 相手の行に同じ語が無い、英字の語。
  private var fewRest: [TokenBag.Word] = []
  private var manyRest: [TokenBag.Word] = []

  /// 両側に残る字の数 `common` が、両側の字数の和 `total` に対して、対にする基準に届くか。
  static func isSimilar(common: Int, total: Int) -> Bool {
    200 * common >= similarPercent * total
  }

  /// 順序を保って、似ている度合いの合計が最大になる行の組（添字は渡したスライスのもの）。度合いは、同じ語の並び順を問わずに測る
  /// （並び順を保った度合いは、組が決まってから呼び出し元が確かめる）。
  mutating func similarLines(
    _ old: ArraySlice<LineTokens>, _ new: ArraySlice<LineTokens>
  ) -> [(old: Int, new: Int)] {
    guard old.count > new.count else {
      return matches(old, new).map { (old.startIndex + $0, new.startIndex + $1) }
    }
    return matches(new, old).map { (old.startIndex + $1, new.startIndex + $0) }
  }

  /// 少ない側 `few` と多い側 `many` の行の組。少ない側の 1 行の語の数を表に広げ、多い側の行ごとに引く。
  private mutating func matches(
    _ few: ArraySlice<LineTokens>, _ many: ArraySlice<LineTokens>
  ) -> [(few: Int, many: Int)] {
    guard !few.isEmpty, !many.isEmpty else { return [] }
    let fewBags = few.map(TokenBag.init)
    let manyBags = many.map(TokenBag.init)
    let end = (fewBags + manyBags).reduce(0) { max($0, $1.idEnd) }
    if counts.count < end {
      counts.append(contentsOf: repeatElement(0, count: end - counts.count))
    }
    var spread: Int?
    let result = OrderedMatching.best(fewBags.count, manyBags.count) { row, column in
      if spread != row {
        if let spread { fewBags[spread].erase(from: &counts) }
        fewBags[row].spread(over: &counts)
        spread = row
      }
      return score(fewBags[row], manyBags[column])
    }
    if let spread { fewBags[spread].erase(from: &counts) }
    return result.map { ($0.old, $0.new) }
  }

  /// 似ている度合い（0…65,536。対にする基準に届かなければ 0）。`few` は `counts` に広げてある行。空白だけの行どうしは基準
  /// ちょうどとみなし、字のある行の対を優先する。
  private mutating func score(_ few: TokenBag, _ many: TokenBag) -> Int32 {
    let total = few.length + many.length
    guard total > 0 else { return Int32(65_536 * Self.similarPercent / 100) }
    // 長さの差だけで基準に届かない組は、語を比べない。
    guard Self.isSimilar(common: min(few.length, many.length), total: total) else { return 0 }
    let letters = commonLength(many.letters)
    var common = letters + commonLength(many.others)
    let most = min(few.lettersLength, many.lettersLength) - letters
    if most > 0, Self.isSimilar(common: common + most, total: total) {
      common += keptLength(few, many, common: common, total: total)
    }
    return Self.isSimilar(common: common, total: total) ? Int32(2 * common * 65_536 / total) : 0
  }

  /// `counts` に広げてある行と同じ語の字数。
  private func commonLength(_ words: [TokenBag.Word]) -> Int {
    var length: Int32 = 0
    for word in words { length += min(counts[Int(word.id)], word.count) * word.length }
    return Int(length)
  }

  /// 相手の行に同じ語が無い英字の語を、行の中の順に `fewRest`・`manyRest` へ集める。両側にある語は、数の差だけ残る。
  /// `few` は `counts` に広げてある行。
  private mutating func collectRest(_ few: TokenBag, _ many: TokenBag) {
    fewRest.removeAll(keepingCapacity: true)
    manyRest.removeAll(keepingCapacity: true)
    for word in many.letters {
      for _ in 0..<max(0, word.count - counts[Int(word.id)]) { manyRest.append(word) }
      counts[Int(word.id)] -= word.count
    }
    for word in few.letters {
      for _ in 0..<max(0, counts[Int(word.id)]) { fewRest.append(word) }
    }
    for word in many.letters { counts[Int(word.id)] += word.count }
  }

  /// 相手の行に同じ語が無い英字の語のうち、片方がもう片方に字を足しただけの語の組の、両側に残る字数。組は、順序を保って、字数の
  /// 合計が最大になるように選ぶ。基準に届かないと決まれば、残りは比べない。
  private mutating func keptLength(
    _ few: TokenBag, _ many: TokenBag, common: Int, total: Int
  ) -> Int {
    collectRest(few, many)
    guard fewRest.count * manyRest.count <= Self.maximumWordProduct else { return 0 }
    // 見終えた `fewRest` の語と、`manyRest` の先頭から添字の数だけの語で作れる、残る字数の合計の最大。
    var longest = [Int32](repeating: 0, count: manyRest.count + 1)
    var rest = fewRest.reduce(0) { $0 + $1.length }
    for word in fewRest {
      var diagonal: Int32 = 0
      for (index, other) in manyRest.enumerated() {
        var best = max(longest[index], longest[index + 1])
        // 字を足しただけの 2 語では、短い方の字がすべて残る。
        let length = diagonal + min(word.length, other.length)
        if length > best, word.first == other.first || word.last == other.last,
          few.tokens.kept(Int(word.token), in: many.tokens, Int(other.token)) != nil
        {
          best = length
        }
        diagonal = longest[index + 1]
        longest[index + 1] = best
      }
      rest -= word.length
      guard Self.isSimilar(common: common + Int(longest[manyRest.count] + rest), total: total)
      else { return 0 }
    }
    return Int(longest[manyRest.count])
  }
}

/// 1 行の語を、同じ語ごとに数えたもの（空白は除く）。英字の語は、行の中の順に並べる。
private struct TokenBag {
  struct Word {
    let id: Int32
    let length: Int32
    /// 行の中の最初の位置（語の添字）。
    let token: Int32
    let first: UInt16
    let last: UInt16
    var count: Int32 = 1
  }

  let tokens: LineTokens
  private(set) var letters: [Word] = []
  private(set) var others: [Word] = []
  let lettersLength: Int
  /// 語の番号の上端。
  let idEnd: Int

  init(_ tokens: LineTokens) {
    self.tokens = tokens
    let words = { (kind: LineTokens.Kind) in
      tokens.ids.indices.filter { tokens.kinds[$0] == kind }
        .map { token in
          let units = tokens.units(of: token)
          return Word(
            id: tokens.ids[token], length: Int32(units.count), token: Int32(token),
            first: units[units.startIndex], last: units[units.endIndex - 1])
        }
        .sorted { ($0.id, $0.token) < ($1.id, $1.token) }
        .reduce(into: [Word]()) { result, word in
          if result.last?.id == word.id {
            result[result.count - 1].count += 1
          } else {
            result.append(word)
          }
        }
    }
    letters = words(.letters).sorted { $0.token < $1.token }
    others = words(.other)
    idEnd = Int(tokens.ids.max() ?? -1) + 1
    lettersLength = letters.reduce(0) { $0 + Int($1.count * $1.length) }
  }

  /// 空白を除いた字数。
  var length: Int { tokens.visibleLength }

  func spread(over counts: inout [Int32]) {
    for word in letters { counts[Int(word.id)] = word.count }
    for word in others { counts[Int(word.id)] = word.count }
  }

  func erase(from counts: inout [Int32]) {
    for word in letters { counts[Int(word.id)] = 0 }
    for word in others { counts[Int(word.id)] = 0 }
  }
}
