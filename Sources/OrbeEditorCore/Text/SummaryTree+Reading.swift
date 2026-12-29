extension SummaryTree {
  public func elements(from index: Int) -> Elements {
    Elements(root: root, from: index)
  }

  public struct Elements: Sequence, IteratorProtocol {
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

    public mutating func nextSummary() -> Summary? {
      guard position < leaf.count else { return next()?.summary }
      position += 1
      return leaf[position - 1].summary
    }
  }
}

extension SummaryTree {
  public func visit(
    entering enter: (Summary, Summary) -> Bool, _ visit: (Int, Summary, Element) -> Bool
  ) {
    var index = 0
    var before = Summary.zero
    _ = Self.visit(root, &index, &before, enter, visit)
  }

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
