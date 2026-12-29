public struct SummaryTree<Element: TreeElement> {
  public typealias Summary = Element.Summary

  static var maximumFanout: Int { 16 }
  static var minimumFanout: Int { 8 }

  private(set) var root: Node

  public init(_ elements: some Collection<Element>) {
    root = Self.build(Array(elements))
  }

  public var summary: Summary { root.summary }
  public var count: Int { root.count }
  public var isEmpty: Bool { root.count == 0 }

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

  public func locate(_ position: Int, by metric: (Summary) -> Int) -> (index: Int, before: Summary)
  {
    let found = locateElement(position, by: metric)
    return (found.index, found.before)
  }

  public struct Located {
    public let index: Int
    public let before: Summary
    public let summary: Summary
  }

  public func locateElement(_ position: Int, by metric: (Summary) -> Int) -> Located {
    guard position < metric(root.summary) else {
      return Located(index: root.count, before: root.summary, summary: .zero)
    }
    var node = root
    var index = 0
    var before = Summary.zero
    while true {
      let parts = node.parts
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

  struct Part {
    let count: Int
    let summary: Summary
  }

  final class Node: @unchecked Sendable {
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

    var fanout: Int { height == 0 ? elements.count : children.count }

    var isValidChild: Bool { fanout >= SummaryTree.minimumFanout }

    func recompute() {
      parts =
        height == 0
        ? elements.map { Part(count: 1, summary: $0.summary) }
        : children.map { Part(count: $0.count, summary: $0.summary) }
      count = parts.reduce(0) { $0 + $1.count }
      summary = parts.reduce(.zero) { $0 + $1.summary }
    }
  }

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

  private static func build(_ elements: [Element]) -> Node {
    var level = split(elements).map { Node(elements: Array($0)) }
    while level.count > 1 {
      level = split(level).map { Node(children: Array($0)) }
    }
    return level.first ?? Node(elements: [])
  }

  private static func split<T>(_ items: [T]) -> [ArraySlice<T>] {
    guard items.count > maximumFanout else { return [items[...]] }
    let parts = (items.count + maximumFanout - 1) / maximumFanout
    return (0..<parts).map { part in
      items[(items.count * part / parts)..<(items.count * (part + 1) / parts)]
    }
  }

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

  private static func normalized(_ node: Node) -> Node {
    var node = node
    while node.height > 0 && node.children.count == 1 { node = node.children[0] }
    return node
  }
}

extension SummaryTree: Sendable where Element: Sendable {}
