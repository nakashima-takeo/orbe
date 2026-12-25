import OrbeEditorCore

extension EditorDiffList {
  func isCollapsed(_ key: EditorDiff.Key) -> Bool {
    index[key].map { entries[$0].collapsed } ?? false
  }

  func setCollapsedState(_ collapsed: Bool, of key: EditorDiff.Key) {
    if let position = index[key] { entries[position].collapsed = collapsed }
  }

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

  func commentBandDidArrive(in key: EditorDiff.Key) {
    if isCollapsed(key) { setCollapsed(false, of: key) }
  }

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
