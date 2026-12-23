/// `start` から `next` をたどって届くもの。`start` 自身は、戻る経路があるときだけ含む。
struct Reachability<Node: Hashable> {
  /// 近い順。
  let nodes: [Node]
  private let start: Node
  private let previous: [Node: Node]

  init(from start: Node, next: (Node) -> [Node]) {
    var found = [start]
    var previous: [Node: Node] = [:]
    var index = 0
    while index < found.count {
      let node = found[index]
      index += 1
      for neighbor in next(node) where previous[neighbor] == nil {
        previous[neighbor] = node
        found.append(neighbor)
      }
    }
    self.start = start
    self.previous = previous
    nodes = Array(found.dropFirst())
  }

  func contains(_ node: Node) -> Bool { previous[node] != nil }

  /// `start` へ戻る最短の経路（両端に `start`）。無ければ nil。
  var cycle: [Node]? {
    var path = [start]
    while let node = previous[path[path.count - 1]] {
      path.append(node)
      if node == start { return path.reversed() }
    }
    return nil
  }
}
