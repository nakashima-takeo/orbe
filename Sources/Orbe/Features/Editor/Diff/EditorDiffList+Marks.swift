import OrbeEditorCore

/// 差分の並びの区画の畳みを、ファイルごとの確認済みの印に合わせる。
extension EditorDiffList {
  /// ファイルごとの印 `isMarked` に、区画の畳みを追従させる（一覧の形の並びだけ。個別の並びでは何もしない）。区画が最後に合わせたときの印と今の印が違う区画
  /// だけ、印が付いていれば畳み、外れていれば開く。合わせた後に手で開き直した区画は、次に印が変わるまで開いたまま。区画の
  /// 列の置き直しは 1 回。
  func followMarks(_ isMarked: (EditorDiff.Key) -> Bool) {
    guard shape == .files else { return }
    var changed: [(key: EditorDiff.Key, marked: Bool)] = []
    for (position, key) in files.enumerated() {
      let marked = isMarked(key)
      guard marks[position] != marked else { continue }
      marks[position] = marked
      if isCollapsed(key) != marked { changed.append((key, marked)) }
    }
    guard !changed.isEmpty else { return }
    perform {
      for (key, marked) in changed {
        states[key, default: SectionState()].collapsed = marked
        unsettled.insert(key)
        if marked, revealing == key { revealing = nil }
      }
      update()
    }
    for (key, _) in changed where derivedHeaders.contains(key) { refreshHeader(key) }
  }
}
