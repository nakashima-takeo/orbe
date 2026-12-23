import OrbeEditorCore

/// 改名——検索し直さずに、結果のパスだけを移す（一致は変わっていない。並びと折りたたみと選択を保つ）。
extension ProjectSearch {
  /// `move`（根からの相対）の改名が済んだ（文書は新しい場所に在る）。新しい名前が既定の除外に当たるまとまりは落とす。検索の
  /// 途中なら、前のパスの結果が届くのでやり直す。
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

  /// 開いている文書ごとの状態のパスを移す。前のパスの取り直しは、予約も走っているものも止め、取り直しを頼んでいた文書の
  /// 新しいパスを返す。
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
