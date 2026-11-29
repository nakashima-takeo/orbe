import Foundation

/// 前向きの読み。
extension SummaryTree {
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
      guard advance() else { return nil }
      return leaf[position - 1]
    }

    /// 次の要素の要約（要素を写さない）。
    public mutating func nextSummary() -> Summary? {
      guard advance() else { return nil }
      return leaf[position - 1].summary
    }

    /// 次の要素へ進む（無ければ false）。進んだ先は `leaf[position - 1]`。
    private mutating func advance() -> Bool {
      while position >= leaf.count {
        guard let top = stack.last else { return false }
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
      return true
    }
  }
}
