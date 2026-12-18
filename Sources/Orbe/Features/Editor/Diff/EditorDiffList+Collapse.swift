import OrbeEditorCore

/// 差分の並びの区画の畳み——畳む・開く、ファイルごとの確認済みの印への追従。
extension EditorDiffList {
  /// 区画 `key` を畳んでいるか。
  func isCollapsed(_ key: EditorDiff.Key) -> Bool {
    index[key].map { entries[$0].collapsed } ?? false
  }

  /// 区画 `key` の畳んだかを `collapsed` にする（列に無ければ何もしない）。
  func setCollapsedState(_ collapsed: Bool, of key: EditorDiff.Key) {
    if let position = index[key] { entries[position].collapsed = collapsed }
  }

  /// 区画 `key` を畳む・開く（畳んだ区画は見出しだけ）。
  func setCollapsed(_ collapsed: Bool, of key: EditorDiff.Key) {
    guard shape == .files, index[key] != nil, isCollapsed(key) != collapsed else { return }
    var clearedSelection = false
    surfaces.transact {
      if collapsed, lineSelection?.key == key {
        lineSelection = nil
        clearedSelection = true
      }
      perform {
        setCollapsedState(collapsed, of: key)
        unsettled.insert(key)
        if collapsed, revealing == key { revealing = nil }
        update()
      }
      refreshHeader(key)
      if clearedSelection {
        onLineSelectionChange?(.cleared(compensateScroll: true))
      }
    }
  }

  /// 区画 `key` に PR のコメントの書き込みの結果の帯が届いた——畳んだ区画には帯を出す所が無いので、畳んでいれば開く（確認済みの
  /// 印は変えない。手で開き直したときと同じく、次に印が変わるまで開いたまま）。開いた区画の差分 1 つの層が帯を引き継いで出す。
  func commentBandDidArrive(in key: EditorDiff.Key) {
    if isCollapsed(key) { setCollapsed(false, of: key) }
  }

  /// ファイルごとの印 `isMarked` に、区画の畳みを追従させる（一覧の形の並びだけ。個別の並びでは何もしない）。区画が最後に合わせたときの印と今の印が違う区画
  /// だけ、印が付いていれば畳み、外れていれば開く。合わせた後に手で開き直した区画は、次に印が変わるまで開いたまま。区画の
  /// 列の置き直しは 1 回。
  func followMarks(_ isMarked: (EditorDiff.Key) -> Bool) {
    guard shape == .files else { return }
    var changed: [(key: EditorDiff.Key, marked: Bool)] = []
    for position in entries.indices {
      let key = entries[position].key
      let marked = isMarked(key)
      guard entries[position].mark != marked else { continue }
      entries[position].mark = marked
      if entries[position].collapsed != marked { changed.append((key, marked)) }
    }
    guard !changed.isEmpty else { return }
    perform {
      for (key, marked) in changed {
        setCollapsedState(marked, of: key)
        unsettled.insert(key)
        if marked, revealing == key { revealing = nil }
      }
      update()
    }
    for (key, _) in changed where derivedHeaders.contains(key) { refreshHeader(key) }
  }
}
