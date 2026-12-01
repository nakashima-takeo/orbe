import Foundation

/// PR のパネルの変更ファイルの列の選択・キー・押下（ソース管理の変更の列と同じ型。→ `PrListSource`）。
extension PrPanel {
  /// 選んだ行を本体に出す——ファイル行ならその PR の diff を開き、「概要」の行なら概要を出す（フォルダ・選択なしは何も
  /// しない）。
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

  /// 変更ファイル `path` の、今の PR の diff（PR が無ければ nil）。
  func diffKey(of path: String) -> EditorDiff.Key? {
    state.map { EditorDiff.Key(root: root, path: path, kind: .pullRequest($0)) }
  }

  /// ↑↓: 行を順に渡る。未選択なら先頭の行。ファイル行か「概要」の行へ動けば本体に出す（間引く）。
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

  /// ←: 開いたフォルダなら畳み、そうでなければ親のフォルダへ動く（いちばん上の段・「概要」の行では何もしない）。
  func moveLeft(in layout: PrLayout) {
    guard let selection, let row = layout.index[selection] else { return }
    switch layout.items[row] {
    case .folder(_, _, _, let isOpen, _) where isOpen: toggleFolder(at: row, in: layout)
    case .folder, .file:
      if let parent = layout.parent(of: row) { select(layout.id(at: parent)) }
    case .overview: break
    }
  }

  /// →: 畳んだフォルダなら開き、開いていれば最初の子の行へ動く（ファイル行なら diff を開く）。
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

  /// Enter: ファイル行は開いて本文へ、フォルダは開閉、「概要」は概要を出す。
  func activateSelection(in layout: PrLayout) {
    guard let selection, let row = layout.index[selection] else { return }
    switch layout.items[row] {
    case .folder: toggleFolder(at: row, in: layout)
    case .file: openSelection(.commit)
    case .overview: openSelection(.browse)
    }
  }

  // MARK: - 押下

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

  /// 行の中の部品を押した。チェックは確認済みの切り替え（フォルダは配下をまとめて）。行のクリックにはならない。押した行と
  /// 後継の行（その行と配下の後の、最初の変更ファイルの行。無ければ前の行）を錨として返す——絞り込みで押した行が消えても、
  /// 同じ位置で続けて押すと次の行が次々に処理され、後継が尽きた後にポインタの下へ来た行は働かない。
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

  /// 行 `row` と配下を除いた後継の行（後ろの最初の変更ファイルの行、無ければ前の変更ファイルの行。無ければ nil）。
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

/// PR のパネルの行の中の部品（行の view が位置から答え、パネルが意味へ写す）。
enum PrControl: Int {
  /// 確認済みのチェック（ファイル・フォルダ）。
  case viewed
}
