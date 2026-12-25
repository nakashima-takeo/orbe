import Foundation

extension ScmPanel {
  var listState: EditorListState {
    if isManaged == false { return .none }
    if tab == .graph {
      if commitTree.hasSelectableRows { return .rows }
      return (isManaged == nil || isReadingGraph) ? .coming : .none
    }
    if isManaged == nil || changesArePending { return .coming }
    return layout.items.isEmpty ? .none : .rows
  }

  func observeListState(_ reported: EditorListState) {
    withObservationTracking {
      _ = listState
    } onChange: { [weak self] in
      DispatchQueue.main.async {
        guard let self else { return }
        let state = self.listState
        if state != reported { self.onListStateChange() }
        self.observeListState(state)
      }
    }
  }

  struct Opening: Equatable {
    let focusesText: Bool

    static let browse = Opening(focusesText: false)
    static let commit = Opening(focusesText: true)
  }

  func openSelection(_ opening: Opening) {
    navigation.drop()
    guard let selection else { return }
    onOpenRow(selection, opening)
  }

  func rowID(of key: EditorDiff.Key) -> ScmRowID? {
    switch key.kind {
    case .workingTree: .file(.changes, key.path)
    case .staged: .file(.staged, key.path)
    case .allChanges, .pullRequest, .commit: nil
    }
  }

  func file(of key: EditorDiff.Key) -> ScmChanges.File? {
    switch key.kind {
    case .workingTree: changes.file(in: .changes, path: key.path)
    case .staged: changes.file(in: .staged, path: key.path)
    case .allChanges: changes.file(inAll: key.path)
    case .pullRequest, .commit: nil
    }
  }

  func lineCounts(of key: EditorDiff.Key) -> GitLineCounts? {
    let kind: RootFiles.CountedDiffKind
    switch key.kind {
    case .workingTree: kind = .workingTree
    case .staged: kind = .staged
    case .allChanges: kind = .allChanges
    case .pullRequest, .commit: return nil
    }
    return liveFiles?.lineCounts[RootFiles.CountedDiff(path: key.path, kind: kind)]
  }

  func reveal(_ id: ScmRowID, reveals: Bool = true) -> Bool {
    let exists =
      switch id {
      case .allChanges, .section: layout.index[id] != nil
      case .file(let section, let path): changes.file(in: section, path: path) != nil
      }
    guard exists else { return false }
    select(id, reveals: reveals)
    return true
  }

  func moveSelection(by delta: Int, isRepeat: Bool, in layout: ScmLayout) {
    let rows = layout.items.indices
    guard !rows.isEmpty else { return }
    let before = selection
    var row: Int? = rows.first
    if let selection, let current = layout.index[selection] {
      row = current + delta
      while let next = row, rows.contains(next), layout.id(at: next) == nil { row = next + delta }
      if let next = row, !rows.contains(next) { row = nil }
    }
    if let row, let id = layout.id(at: row) { select(id) }
    if selection != before { navigation.didNavigate(isRepeat: isRepeat) }
  }

  func moveLeft(isRepeat: Bool) {
    guard case .file(let section, _)? = selection else { return }
    select(.section(section))
    navigation.didNavigate(isRepeat: isRepeat)
  }

  func moveRight(isRepeat: Bool, in layout: ScmLayout) {
    guard case .section(let section)? = selection,
      let range = layout.fileRanges[section], !range.isEmpty,
      let first = layout.id(at: range.lowerBound)
    else { return }
    select(first)
    navigation.didNavigate(isRepeat: isRepeat)
  }

  func activateSelection() {
    openSelection(.commit)
  }

  func click(_ row: Int, in layout: ScmLayout) {
    guard let id = layout.id(at: row) else { return }
    select(id)
    openSelection(.browse)
  }

  func doubleClick(_ row: Int, in layout: ScmLayout) {
    guard let id = layout.id(at: row) else { return }
    select(id)
    openSelection(.commit)
  }

  func performBulk(_ control: ScmControl) {
    switch control {
    case .unstageAll where !changes.staged.isEmpty: unstage(changes.staged.map(\.row))
    case .stageAll where !changes.committable.isEmpty: stage(changes.committable.map(\.row))
    case .discardAll where !changes.discardable.isEmpty: onDiscard(changes.discardable)
    default: break
    }
  }

  @discardableResult
  func press(_ row: Int, _ control: ScmControl, in layout: ScmLayout) -> RowListAnchor<ScmRowID>? {
    guard row < layout.items.count else { return nil }
    switch layout.items[row] {
    case .header: performBulk(control)
    case .file(let section, let file):
      switch control {
      case .stage:
        stage([file.row])
        return layout.anchor(pressing: row, in: section)
      case .unstage:
        unstage([file.row])
        return layout.anchor(pressing: row, in: section)
      case .discard:
        onDiscard([file])
        return ScmDiscardGate.needsConfirmation([file])
          ? nil : layout.anchor(pressing: row, in: section)
      default: break
      }
    case .allChanges, .note: break
    }
    return nil
  }
}

enum ScmControl: Int {
  case discard, stage, unstage
  case discardAll, stageAll, unstageAll
}
