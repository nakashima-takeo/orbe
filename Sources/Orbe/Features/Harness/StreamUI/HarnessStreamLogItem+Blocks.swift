extension HarnessStreamLogItem {
  struct Body: Equatable {
    let blocks: [BodyBlock]
    let ids: [Int]

    init(_ blocks: [BodyBlock]) {
      self.blocks = blocks
      ids = Array(blocks.indices)
    }

    private init(blocks: [BodyBlock], ids: [Int]) {
      self.blocks = blocks
      self.ids = ids
    }

    func updating(with next: [BodyBlock]) -> Self {
      guard blocks != next else { return self }
      var available = Array(blocks.indices)
      var matches = [Int?](repeating: nil, count: next.count)

      func match(requiringUnique: Bool = false, _ accepts: (Int, Int) -> Bool) {
        for index in next.indices where matches[index] == nil {
          guard let offset = available.firstIndex(where: { accepts($0, index) }) else { continue }
          if requiringUnique {
            let before = available[offset]
            guard !available.contains(where: { $0 != before && accepts($0, index) }),
              !next.indices.contains(where: {
                $0 != index && matches[$0] == nil && accepts(before, $0)
              })
            else { continue }
          }
          matches[index] = ids[available.remove(at: offset)]
        }
      }

      match { blocks[$0] == next[$1] }
      match { before, after in
        switch (blocks[before], next[after]) {
        case (.toolOutput, .toolOutput): true
        case (.diff(let path, _, _), .diff(let nextPath, _, _)): !path.isEmpty && path == nextPath
        default: false
        }
      }
      match(requiringUnique: true) { before, after in
        guard case .diff(_, let result, _) = blocks[before],
          case .diff(_, let nextResult, _) = next[after]
        else { return false }
        return result == nextResult
      }
      match { $0 == $1 && blocks[$0].canReuseView(for: next[$1]) }
      var nextId = (ids.max() ?? -1) + 1
      let nextIds = matches.map { id in
        if let id { return id }
        defer { nextId += 1 }
        return nextId
      }
      return Self(blocks: next, ids: nextIds)
    }

    func removedFocusParts(next: Self) -> Set<HarnessStreamFocusScope.LogPart> {
      guard self != next else { return [] }
      let remaining = Dictionary(uniqueKeysWithValues: zip(next.ids, next.blocks))
      var parts: Set<HarnessStreamFocusScope.LogPart> = []
      for (id, block) in zip(ids, blocks) {
        let retained = remaining[id].flatMap { block.canReuseView(for: $0) ? $0 : nil }
        if block.hasFocusableBody, retained?.hasFocusableBody != true { parts.insert(.body(id)) }
        if block.hasSelectablePath, retained?.hasSelectablePath != true { parts.insert(.path(id)) }
      }
      return parts
    }
  }
}

extension HarnessStreamLogItem.BodyBlock {
  fileprivate var hasFocusableBody: Bool {
    guard case .diff(_, let result, _) = self else { return true }
    return !result.isInputTooLarge && !result.rows.isEmpty
  }

  fileprivate var hasSelectablePath: Bool {
    guard case .diff(let path, _, nil) = self else { return false }
    return !HarnessDiffText.displayPath(path, isApplied: false).isEmpty
  }

  fileprivate func canReuseView(for other: Self) -> Bool {
    switch (self, other) {
    case (.diff(let path, let result, _), .diff(let nextPath, let nextResult, _)):
      path == nextPath || result == nextResult
    case (.prose, .prose), (.code, .code), (.toolOutput, .toolOutput), (.detailLine, .detailLine),
      (.sessionLink, .sessionLink):
      true
    default:
      false
    }
  }
}
