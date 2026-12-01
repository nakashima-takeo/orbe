/// 要約付きの B 木。葉は要素の列、節は子の列と要約の和を持つ。値として写すのは O(1) で、変更は根から葉までの経路だけを
/// 写す——写しは変わらないので、要素が Sendable なら別のスレッドへ渡してロックなしで読める。すべての葉は同じ深さにあり、
/// 根を除く節の子（葉の要素）の数は `minimumFanout...maximumFanout`。
public struct SummaryTree<Element: TreeElement> {
  public typealias Summary = Element.Summary

  static var maximumFanout: Int { 16 }
  static var minimumFanout: Int { 8 }

  private(set) var root: Node

  public init(_ elements: some Collection<Element>) {
    root = Self.build(Array(elements))
  }

  public var summary: Summary { root.summary }
  /// 要素の数。
  public var count: Int { root.count }
  public var isEmpty: Bool { root.count == 0 }

  /// `index` 番目の要素（O(log n)）。
  public subscript(index: Int) -> Element {
    precondition(index >= 0 && index < count, "番号が木の外")
    var node = root
    var index = index
    while node.height > 0 {
      let parts = node.parts
      var child = 0
      while index >= parts[child].count {
        index -= parts[child].count
        child += 1
      }
      node = node.children[child]
    }
    return node.elements[index]
  }

  /// 成分 `metric` で `position` を含む要素——`metric` の累積が初めて `position` を超える要素の番号と、その前の要素の
  /// 要約の和。`position` が全体の和以上なら（`count`、全体の和）。`metric` は要約の単調な成分であること。
  public func locate(_ position: Int, by metric: (Summary) -> Int) -> (index: Int, before: Summary)
  {
    let found = locateElement(position, by: metric)
    return (found.index, found.before)
  }

  /// `locate` と同じ探索で見つけた要素——番号と、その前の要素の要約の和と、要素の要約（`position` が全体の和以上なら
  /// ゼロの要約）。
  public struct Located {
    public let index: Int
    public let before: Summary
    public let summary: Summary
  }

  /// `locate` と同じ探索で、見つけた要素の要約も返す。
  public func locateElement(_ position: Int, by metric: (Summary) -> Int) -> Located {
    guard position < metric(root.summary) else {
      return Located(index: root.count, before: root.summary, summary: .zero)
    }
    var node = root
    var index = 0
    var before = Summary.zero
    while true {
      let parts = node.parts
      // 節の最後の子には、比べずに入る（節の和は `position` を超えるので、答えはその子の中に在る）。
      let last = node.height > 0 ? parts.count - 1 : parts.count
      var child = 0
      while child < last {
        let through = before + parts[child].summary
        if metric(through) > position { break }
        before = through
        index += parts[child].count
        child += 1
      }
      guard node.height > 0 else {
        return Located(index: index, before: before, summary: parts[child].summary)
      }
      node = node.children[child]
    }
  }

  /// `index` 番目より前の要素の要約の和。
  public func prefix(upTo index: Int) -> Summary {
    guard index < root.count else { return root.summary }
    var node = root
    var index = index
    var before = Summary.zero
    while true {
      let parts = node.parts
      var child = 0
      while index >= parts[child].count {
        before += parts[child].summary
        index -= parts[child].count
        child += 1
      }
      guard node.height > 0 else { return before }
      node = node.children[child]
    }
  }

  /// 要素の区間を置き換える。区間が 1 つの葉の中に収まり、置き換えた葉の要素の数が範囲に収まるときは、その葉までの経路を
  /// 写すだけで済む（打鍵の多く）。それ以外は切り分けて繋ぎ直す（O(log n + k)）。
  public mutating func replaceSubrange(_ range: Range<Int>, with elements: some Collection<Element>)
  {
    precondition(range.lowerBound >= 0 && range.upperBound <= root.count, "区間が木の外")
    let new = Array(elements)
    if Self.fitsInLeaf(root, range, adding: new.count, isRoot: true) {
      Self.splice(&root, range, new)
      return
    }
    var result = Self.slice(root, 0..<range.lowerBound)
    if !new.isEmpty { result = Self.concat(result, Self.build(new)) }
    result = Self.concat(result, Self.slice(root, range.upperBound..<root.count))
    root = Self.normalized(result)
  }

  // MARK: - 節

  /// 節の子（葉なら要素）1 つの、要素の数と要約。
  struct Part {
    let count: Int
    let summary: Summary
  }

  /// 木の節。不変条件: 共有されている節（参照が 2 つ以上）は変更しない——変更は `isKnownUniquelyReferenced` で一意と
  /// 確かめた節か、作ったばかりの節にだけ行う。これで、値として写した木（別のスレッドへ渡した写しを含む）から見える節は
  /// 決して変わらず、ロックなしで読める。コンパイラはこの規律を見られないので `@unchecked Sendable` とする。
  ///
  /// 子ごとの数と要約を、子とは別に 1 つの列（`parts`）に持つ——探索は、降りる子の節以外には触れず、この列を
  /// 読む（子の節を読むたびに、参照カウントが掛かる）。
  ///
  /// 変わるプロパティは、読み書きのたびに行う動的な排他性の検査を外す（`@exclusivity(unchecked)`）。上の不変条件により、
  /// 変える節を持っているのはそれを変えている呼び手だけなので、同じ節への読み書きは重ならない。この不変条件は `splice` が
  /// 確かめる（debug）。
  final class Node: @unchecked Sendable {
    /// 葉は 0。
    let height: Int
    @exclusivity(unchecked) private(set) var count: Int
    @exclusivity(unchecked) private(set) var summary: Summary
    @exclusivity(unchecked) var children: [Node]
    @exclusivity(unchecked) var elements: [Element]
    @exclusivity(unchecked) private(set) var parts: [Part]

    init(elements: [Element]) {
      height = 0
      self.elements = elements
      children = []
      parts = elements.map { Part(count: 1, summary: $0.summary) }
      count = elements.count
      summary = parts.reduce(.zero) { $0 + $1.summary }
    }

    init(children: [Node]) {
      height = children[0].height + 1
      self.children = children
      elements = []
      parts = children.map { Part(count: $0.count, summary: $0.summary) }
      count = parts.reduce(0) { $0 + $1.count }
      summary = parts.reduce(.zero) { $0 + $1.summary }
    }

    private init(copying node: Node) {
      height = node.height
      count = node.count
      summary = node.summary
      children = node.children
      elements = node.elements
      parts = node.parts
    }

    func copy() -> Node { Node(copying: self) }

    /// 子（葉なら要素）の数。
    var fanout: Int { height == 0 ? elements.count : children.count }

    /// 根でない位置に置いてよい大きさか。
    var isValidChild: Bool { fanout >= SummaryTree.minimumFanout }

    /// 子（要素）を変えた後に、子ごとの数と要約、節自身の数と要約を出し直す。
    func recompute() {
      parts =
        height == 0
        ? elements.map { Part(count: 1, summary: $0.summary) }
        : children.map { Part(count: $0.count, summary: $0.summary) }
      count = parts.reduce(0) { $0 + $1.count }
      summary = parts.reduce(.zero) { $0 + $1.summary }
    }
  }

  // MARK: - 経路を写す変更

  /// 区間（空なら挿入位置）が 1 つの葉に収まり、置き換えた葉の要素の数が範囲に収まるか。
  private static func fitsInLeaf(_ node: Node, _ range: Range<Int>, adding: Int, isRoot: Bool)
    -> Bool
  {
    if node.height == 0 {
      let size = node.elements.count - range.count + adding
      return size <= maximumFanout && (isRoot || size >= minimumFanout)
    }
    guard let (child, local) = child(of: node, containing: range) else { return false }
    return fitsInLeaf(node.children[child], local, adding: adding, isRoot: false)
  }

  private static func splice(_ node: inout Node, _ range: Range<Int>, _ new: [Element]) {
    if !isKnownUniquelyReferenced(&node) { node = node.copy() }
    assert(isKnownUniquelyReferenced(&node), "変える節は参照が一意")
    if node.height == 0 {
      node.elements.replaceSubrange(range, with: new)
    } else {
      let (child, local) = child(of: node, containing: range)!
      splice(&node.children[child], local, new)
    }
    node.recompute()
  }

  /// 区間を丸ごと含む子の番号と、子の中での区間。空の区間は、その位置で終わる子より始まる子を選ぶ（末尾なら最後の子）。
  private static func child(of node: Node, containing range: Range<Int>) -> (Int, Range<Int>)? {
    var start = 0
    for (index, child) in node.children.enumerated() {
      let end = start + child.count
      let isLast = index == node.children.count - 1
      if range.lowerBound < end || (isLast && range.lowerBound == end) {
        guard range.upperBound <= end else { return nil }
        return (index, (range.lowerBound - start)..<(range.upperBound - start))
      }
      start = end
    }
    return nil
  }

  // MARK: - 切り分けと連結

  /// 要素の列から釣り合った木を組む。
  private static func build(_ elements: [Element]) -> Node {
    var level = split(elements).map { Node(elements: Array($0)) }
    while level.count > 1 {
      level = split(level).map { Node(children: Array($0)) }
    }
    return level.first ?? Node(elements: [])
  }

  /// 列を `maximumFanout` 以下の塊に、大きさを揃えて分ける（2 つ以上に分けるなら、どれも `minimumFanout` 以上）。
  private static func split<T>(_ items: [T]) -> [ArraySlice<T>] {
    guard items.count > maximumFanout else { return [items[...]] }
    let parts = (items.count + maximumFanout - 1) / maximumFanout
    return (0..<parts).map { part in
      items[(items.count * part / parts)..<(items.count * (part + 1) / parts)]
    }
  }

  /// 要素の区間の部分木（区間を丸ごと覆う節はそのまま共有する）。
  private static func slice(_ node: Node, _ range: Range<Int>) -> Node {
    if range.isEmpty { return Node(elements: []) }
    if range.lowerBound == 0 && range.upperBound == node.count { return node }
    if node.height == 0 { return Node(elements: Array(node.elements[range])) }
    var result: Node?
    var start = 0
    for child in node.children {
      let end = start + child.count
      if end > range.lowerBound && start < range.upperBound {
        let part = slice(
          child, (max(range.lowerBound, start) - start)..<(min(range.upperBound, end) - start))
        result = result.map { concat($0, part) } ?? part
      }
      start = end
    }
    return result ?? Node(elements: [])
  }

  /// 2 つの木を繋ぐ（高さの差に比例する）。xi-rope の `Node::concat` と同じ手順。
  private static func concat(_ left: Node, _ right: Node) -> Node {
    if left.count == 0 { return right }
    if right.count == 0 { return left }
    if left.height < right.height {
      let first = right.children[0]
      if left.height == right.height - 1 && left.isValidChild {
        return merge([left], Array(right.children))
      }
      let joined = concat(left, first)
      let rest = Array(right.children.dropFirst())
      return joined.height == right.height - 1
        ? merge([joined], rest) : merge(joined.children, rest)
    }
    if left.height > right.height {
      let last = left.children[left.children.count - 1]
      if right.height == left.height - 1 && right.isValidChild {
        return merge(Array(left.children), [right])
      }
      let joined = concat(last, right)
      let rest = Array(left.children.dropLast())
      return joined.height == left.height - 1 ? merge(rest, [joined]) : merge(rest, joined.children)
    }
    if left.isValidChild && right.isValidChild { return Node(children: [left, right]) }
    if left.height == 0 { return mergeLeaves(left.elements + right.elements) }
    return merge(Array(left.children), Array(right.children))
  }

  /// 同じ高さの子の列を 1 つ（収まらなければ 2 つに分けて親を立てた）節にする。
  private static func merge(_ left: [Node], _ right: [Node]) -> Node {
    let children = left + right
    guard children.count > maximumFanout else { return Node(children: children) }
    let cut = min(maximumFanout, children.count - minimumFanout)
    return Node(children: [
      Node(children: Array(children[..<cut])), Node(children: Array(children[cut...])),
    ])
  }

  private static func mergeLeaves(_ elements: [Element]) -> Node {
    guard elements.count > maximumFanout else { return Node(elements: elements) }
    let cut = elements.count / 2
    return Node(children: [
      Node(elements: Array(elements[..<cut])), Node(elements: Array(elements[cut...])),
    ])
  }

  /// 子が 1 つだけの根を畳む。
  private static func normalized(_ node: Node) -> Node {
    var node = node
    while node.height > 0 && node.children.count == 1 { node = node.children[0] }
    return node
  }
}

extension SummaryTree: Sendable where Element: Sendable {}
