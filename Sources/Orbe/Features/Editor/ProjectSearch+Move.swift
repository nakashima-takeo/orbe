import OrbeEditorCore

extension ProjectSearch {
  func pathsDidMove(_ move: PathMove) {
    let refreshing = moveRefreshes(move)
    if results.files.contains(where: { move.destination(of: $0.path) != nil }) {
      results.move(to: move.destination(of:), unless: DefaultExcludes.contains)
      collapsed = Set(collapsed.map { move.destination(of: $0) ?? $0 })
      if let path = anchor.flatMap({ move.destination(of: $0.path) }) {
        anchor = anchor?.moved(to: path)
      }
      resultsDidChange()
    }
    if isSearching {
      search()
    } else {
      for path in refreshing { refresh(path) }
    }
  }

  private func moveRefreshes(_ move: PathMove) -> [String] {
    var refreshing: [String] = []
    let paths = Set(searchedVersions.keys).union(refreshDelays.keys).union(refreshCancels.keys)
    for path in paths {
      guard let destination = move.destination(of: path) else { continue }
      searchedVersions[destination] = searchedVersions.removeValue(forKey: path)
      let delay = refreshDelays.removeValue(forKey: path)
      let cancelled = refreshCancels.removeValue(forKey: path)
      delay?.cancel()
      cancelled?.withLock { $0 = true }
      if delay != nil || cancelled != nil { refreshing.append(destination) }
    }
    return refreshing
  }
}
