import Foundation

extension PrPanel {
  func openSelection(_ opening: ScmPanel.Opening) {
    navigation.drop()
    switch selection {
    case .overview?: onShowOverview()
    case .file(let path)?:
      guard let key = diffKey(of: path) else { return }
      onOpenDiff(key, opening)
    default: break
    }
  }

  func diffKey(of path: String) -> EditorDiff.Key? {
    state.map { EditorDiff.Key(root: root, path: path, kind: .pullRequest($0)) }
  }

  func moveSelection(by delta: Int, isRepeat: Bool, in layout: PrLayout) {
    guard !layout.items.isEmpty else { return }
    let before = selection
    if let selection, let current = layout.index[selection] {
      let next = current + delta
      if layout.items.indices.contains(next) { select(layout.id(at: next)) }
    } else {
      select(layout.id(at: 0))
    }
    guard selection != before else { return }
    switch selection {
    case .file?, .overview?: navigation.didNavigate(isRepeat: isRepeat)
    default: break
    }
  }

  func moveLeft(in layout: PrLayout) {
    guard let selection, let row = layout.index[selection] else { return }
    switch layout.items[row] {
    case .folder(_, _, _, let isOpen, _) where isOpen: toggleFolder(at: row, in: layout)
    case .folder, .file:
      if let parent = layout.parent(of: row) { select(layout.id(at: parent)) }
    case .overview: break
    }
  }

  func moveRight(isRepeat: Bool, in layout: PrLayout) {
    guard let selection, let row = layout.index[selection],
      case .folder(_, _, let depth, let isOpen, _) = layout.items[row]
    else { return }
    guard isOpen else { return toggleFolder(at: row, in: layout) }
    let child = row + 1
    guard layout.items.indices.contains(child), layout.depth(at: child) > depth else { return }
    let id = layout.id(at: child)
    select(id)
    if case .file = id { navigation.didNavigate(isRepeat: isRepeat) }
  }

  func activateSelection(in layout: PrLayout) {
    guard let selection, let row = layout.index[selection] else { return }
    switch layout.items[row] {
    case .folder: toggleFolder(at: row, in: layout)
    case .file: openSelection(.commit)
    case .overview: openSelection(.browse)
    }
  }

  func click(_ row: Int, in layout: PrLayout) {
    guard row < layout.items.count else { return }
    select(layout.id(at: row))
    switch layout.items[row] {
    case .folder: toggleFolder(at: row, in: layout)
    case .file, .overview: openSelection(.browse)
    }
  }

  func doubleClick(_ row: Int, in layout: PrLayout) {
    guard row < layout.items.count, case .file = layout.items[row] else { return }
    select(layout.id(at: row))
    openSelection(.commit)
  }

  @discardableResult
  func press(_ row: Int, _ control: PrControl, in layout: PrLayout) -> RowListAnchor<PrRowID>? {
    guard row < layout.items.count else { return nil }
    switch (layout.items[row], control) {
    case (.file(let path, _, _), .viewed): toggleViewed(path)
    case (.folder(_, _, _, _, let files), .viewed): toggleViewed(folder: files)
    default: return nil
    }
    return RowListAnchor(pressed: layout.id(at: row), successor: successor(of: row, in: layout))
  }

  private func successor(of row: Int, in layout: PrLayout) -> PrRowID? {
    let depth = layout.depth(at: row)
    var next = row + 1
    if case .folder = layout.items[row] {
      while next < layout.items.count, layout.depth(at: next) > depth { next += 1 }
    }
    if next < layout.items.count { return layout.id(at: next) }
    let previous = row - 1
    return layout.filesRows.contains(previous) ? layout.id(at: previous) : nil
  }
}

enum PrControl: Int {
  case viewed
}
