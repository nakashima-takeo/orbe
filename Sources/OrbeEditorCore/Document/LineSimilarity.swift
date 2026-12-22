/// 行どうしの似ている度合い——両側に残る字の数が、両側の字数の平均に占める割合（空白は数えない）。
struct LineSimilarity {
  /// 対にする基準（百分率）。
  private static let similarPercent = 60
  /// 足した字を探すときの、相手の行に同じ語が無い英字の語の数の、両側の積の上限。
  /// 似ている行どうしはそういう語が少ないので、越える組では、一致する語だけを数える。
  private static let maximumWordProduct = 1_024

  /// 比べる 1 行の、語ごとの数（語の番号で引く）。
  private var counts: [Int32] = []
  /// 相手の行に同じ語が無い、英字の語。
  private var oldRest: [TokenBag.Word] = []
  private var newRest: [TokenBag.Word] = []

  /// 両側に残る字の数 `common` が、両側の字数の和 `total` に対して、対にする基準に届くか。
  static func isSimilar(common: Int, total: Int) -> Bool {
    200 * common >= similarPercent * total
  }

  /// 順序を保って、似ている度合いの合計が最大になる行の組（添字は渡したスライスのもの）。度合いは語の並びを問わずに測る（並び
  /// を保った度合いは、組が決まってから呼び手が確かめる）。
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

  /// 似ている度合い（0…65,536。対にする基準に届かなければ 0）。`old` は `counts` に広げてある行。空白だけの行どうしは基準
  /// ちょうどとみなし、字のある行の対を優先する。
  private mutating func score(_ old: TokenBag, _ new: TokenBag) -> Int32 {
    let total = old.length + new.length
    guard total > 0 else { return Int32(65_536 * Self.similarPercent / 100) }
    // 長さの差だけで基準に届かない組は、語を比べない。
    guard Self.isSimilar(common: min(old.length, new.length), total: total) else { return 0 }
    let letters = commonLength(new.letters)
    var common = letters + commonLength(new.others)
    let most = min(old.lettersLength, new.lettersLength) - letters
    if most > 0, Self.isSimilar(common: common + most, total: total) {
      common += keptLength(old, new, common: common, total: total)
    }
    return Self.isSimilar(common: common, total: total) ? Int32(2 * common * 65_536 / total) : 0
  }

  /// `counts` に広げてある行と同じ語の字数。
  private func commonLength(_ words: [TokenBag.Word]) -> Int {
    var length: Int32 = 0
    for word in words { length += min(counts[Int(word.id)], word.count) * word.length }
    return Int(length)
  }

  /// 相手の行に同じ語が無い英字の語のうち、片方がもう片方に字を足しただけの語の組の、両側に残る字数。基準に届かないと決まれば、
  /// 残りは比べない。
  private mutating func keptLength(
    _ old: TokenBag, _ new: TokenBag, common: Int, total: Int
  ) -> Int {
    old.rest(without: new, &oldRest)
    new.rest(without: old, &newRest)
    guard oldRest.count * newRest.count <= Self.maximumWordProduct else { return 0 }
    var length = 0
    var most = oldRest.reduce(0) { $0 + Int($1.length) }
    for word in oldRest {
      var best = (length: 0, index: 0)
      for (index, other) in newRest.enumerated()
      where word.first == other.first || word.last == other.last {
        let kept = old.tokens.kept(Int(word.token), in: new.tokens, Int(other.token))?.length ?? 0
        if kept > best.length { best = (kept, index) }
      }
      length += best.length
      most -= Int(word.length) - best.length
      guard Self.isSimilar(common: common + most, total: total) else { return 0 }
      if best.length > 0 { newRest.remove(at: best.index) }
    }
    return length
  }
}

/// 1 行の語を、同じ語ごとに数えて番号順に並べたもの（空白は除く）。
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
    letters = words(.letters)
    others = words(.other)
    lettersLength = letters.reduce(0) { $0 + Int($1.count * $1.length) }
  }

  /// 空白を除いた字数。
  var length: Int { tokens.visibleLength }
  /// 語の番号の上端。
  var idEnd: Int { Int(max(letters.last?.id ?? -1, others.last?.id ?? -1)) + 1 }

  func spread(over counts: inout [Int32]) {
    for word in letters { counts[Int(word.id)] = word.count }
    for word in others { counts[Int(word.id)] = word.count }
  }

  func erase(from counts: inout [Int32]) {
    for word in letters { counts[Int(word.id)] = 0 }
    for word in others { counts[Int(word.id)] = 0 }
  }

  /// 行 `other` に同じ語が無い英字の語（同じ語は、数の差だけ）。
  func rest(without other: TokenBag, _ rest: inout [Word]) {
    rest.removeAll(keepingCapacity: true)
    var index = 0
    for word in letters {
      while index < other.letters.count, other.letters[index].id < word.id { index += 1 }
      let isShared = index < other.letters.count && other.letters[index].id == word.id
      for _ in 0..<max(0, word.count - (isShared ? other.letters[index].count : 0)) {
        rest.append(word)
      }
    }
  }
}
