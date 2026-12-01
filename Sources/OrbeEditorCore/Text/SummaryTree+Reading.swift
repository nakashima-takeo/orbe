/// 要約付きの B 木の要素を前から読む口と、要約で枝を刈りながら訪れる口（→ `SummaryTree`）。
extension SummaryTree {
  /// `index` 番目から前向きに要素を読む（1 要素あたり償却 O(1)）。
  public func elements(from index: Int) -> Elements {
    Elements(root: root, from: index)
  }

  /// 葉までの経路を積んで、要素を前向きに返す。今の葉の要素は手元に持ち、葉を移るときだけ経路を辿る。
  public struct Elements: Sequence, IteratorProtocol {
    /// 葉より上の経路（節と、次に降りる子の番号）。
    private var stack: [(node: Node, next: Int)] = []
    private var leaf: [Element] = []
    private var position = 0

    init(root: Node, from index: Int) {
      guard index < root.count else { return }
      stack.reserveCapacity(root.height)
      var node = root
      var index = index
      while node.height > 0 {
        for (position, child) in node.children.enumerated() {
          if index < child.count {
            stack.append((node, position + 1))
            node = child
            break
          }
          index -= child.count
        }
      }
      leaf = node.elements
      position = index
    }

    public mutating func next() -> Element? {
      while position >= leaf.count {
        guard let top = stack.last else { return nil }
        if top.next < top.node.children.count {
          stack[stack.count - 1].next += 1
          var node = top.node.children[top.next]
          while node.height > 0 {
            stack.append((node, 1))
            node = node.children[0]
          }
          leaf = node.elements
          position = 0
        } else {
          stack.removeLast()
        }
      }
      position += 1
      return leaf[position - 1]
    }

    /// 次の要素の要約。今の葉の中では、要素を写さずに読む（葉を移るときだけ `next` を通る）。
    public mutating func nextSummary() -> Summary? {
      guard position < leaf.count else { return next()?.summary }
      position += 1
      return leaf[position - 1].summary
    }
  }
}

extension SummaryTree {
  /// 要約で枝を刈りながら、要素を前から訪れる。`enter(before, summary)` が false の部分木（と要素）は読まない——`before`
  /// はその部分木より前の要素の要約の和。`visit(index, before, element)` が false を返したら止める。
  public func visit(
    entering enter: (Summary, Summary) -> Bool, _ visit: (Int, Summary, Element) -> Bool
  ) {
    var index = 0
    var before = Summary.zero
    _ = Self.visit(root, &index, &before, enter, visit)
  }

  /// 続けるなら true。
  private static func visit(
    _ node: Node, _ index: inout Int, _ before: inout Summary,
    _ enter: (Summary, Summary) -> Bool, _ visit: (Int, Summary, Element) -> Bool
  ) -> Bool {
    if node.height == 0 {
      for element in node.elements {
        if enter(before, element.summary), !visit(index, before, element) { return false }
        before += element.summary
        index += 1
      }
      return true
    }
    for child in node.children {
      if enter(before, child.summary) {
        if !Self.visit(child, &index, &before, enter, visit) { return false }
      } else {
        before += child.summary
        index += child.count
      }
    }
    return true
  }
}
