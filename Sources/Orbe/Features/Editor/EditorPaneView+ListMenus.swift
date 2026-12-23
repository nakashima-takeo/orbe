import AppKit
import OrbeEditorCore

/// エクスプローラー・検索結果・開いているファイル（上のバーのボタンと ⌘P の一覧）の右クリックのメニューと、左の列の host と
/// 上のバーの右クリックの振り分け。押した所の対象を一覧から受け、項目を決めるのはここだけ。
extension EditorPaneView {
  func wireListMenus() {
    shell.updateExplorerLayout = { [weak self] change in
      guard let self else { return }
      change(&explorerLayout)
    }
    sideHost.menuAt = { [weak self] point in self?.sideMenu(at: point) }
    shell.barChipFrameDidChange = { [weak self] screen, frame in
      self?.barChipFrames[screen] = frame
    }
    barHost.menuAt = { [weak self] point in self?.barMenu(at: point) }
  }

  /// 左の列の host の点に出すメニュー（エクスプローラーと「未 push のコミット」の行。ほかの行の列のメニューは、その列の view が出す）。
  private func sideMenu(at point: NSPoint) -> NSMenu? {
    switch shell.panel {
    case .files: explorerMenu(at: point)
    case .sourceControl: unpushedCommitMenu(at: point)
    case .search, .pullRequest: nil
    }
  }

  /// 上のバーの点に出すメニュー（Files は今の項目のボタン、Changes はブランチ名の札、PR は PR の札の上だけ）。
  private func barMenu(at point: NSPoint) -> NSMenu? {
    guard let session = group?.editor else { return nil }
    switch session.screen {
    case .files:
      guard let url = session.activeURL, itemButtonFrame?.contains(point) == true else {
        return nil
      }
      return openFileMenu(url)
    case .changes:
      return barChipFrames[.changes]?.contains(point) == true ? branchMenu() : nil
    case .pullRequest:
      return barChipFrames[.pullRequest]?.contains(point) == true ? pullRequestMenu() : nil
    }
  }

  // MARK: - エクスプローラー

  /// 一覧の外と行内入力の行では出さない。行の無い所は根が対象で、枠は付けない。
  private func explorerMenu(at point: NSPoint) -> NSMenu? {
    guard tree.isExplorerShown, let index = explorerLayout.rows.index(at: point) else { return nil }
    let rows = tree.rows
    guard rows.indices.contains(index) else { return rootMenu(rows) }
    let row = rows[index]
    let menu: NSMenu
    let target: String
    switch row.kind {
    case .input:
      return nil
    case .file(let url, _, _):
      target = row.id
      menu = fileMenu(url, path: target)
    case .directory:
      target = explorerLayout.folder(of: row, atX: point.x)
      menu = folderMenu(target)
    }
    explorerMenuMark.attach(target, to: menu)
    return menu
  }

  private func fileMenu(_ url: URL, path: String) -> NSMenu {
    ActionMenu.make([
      openDiffItems(path) + enterReferenceItems(FileReference(url: url)) + revealItems(url),
      copyPathItems(url, relative: path), moveItems(path, isDirectory: false),
    ])
  }

  private func folderMenu(_ directory: String) -> NSMenu {
    let url = tree.url(of: directory)
    return ActionMenu.make([
      folderItems(directory) + revealItems(url), copyPathItems(url, relative: directory),
      moveItems(directory, isDirectory: true),
    ])
  }

  private func rootMenu(_ rows: [FileTree.Row]) -> NSMenu {
    let isAnyExpanded = rows.contains { $0.kind == .directory(isExpanded: true) }
    return ActionMenu.make([
      folderItems("") + revealItems(tree.url(of: "")),
      isAnyExpanded ? [treeItem(.editorCollapseAll) { $0.tree.collapseAll() }] : [],
    ])
  }

  // MARK: - 開いているファイル

  /// 開いている文書 `url` のメニュー。「ほか」と「すべて」が指すのは、今開いている文書。
  func openFileMenu(_ url: URL) -> NSMenu? {
    guard let session = group?.editor, session.document(at: url) != nil else { return nil }
    let open = session.documents.map(\.url)
    let path = tree.relativePath(of: url)
    var closing = [item(.editorOpenFilesCloseFile) { $0.requestClose([url]) }]
    if open.count > 1 {
      closing.append(
        item(.editorMenuCloseOthers) { $0.requestClose(open.filter { $0 != url }) })
    }
    closing.append(item(.editorMenuCloseAll) { $0.requestClose(open) })
    let keepOpen =
      session.previewURL == url
      ? [item(.editorOpenFilesKeepOpen) { $0.group?.editor.pin(url) }] : []
    return ActionMenu.make([
      closing, keepOpen + openDiffItems(path) + revealItems(url),
      copyPathItems(url, relative: path),
    ])
  }

  // MARK: - 検索結果

  func searchResultMenu(_ row: ProjectSearch.Row) -> NSMenu {
    let path = row.id.path
    let url = searchResultURL(path)
    switch row {
    case .match(_, _, let match):
      let line = match.line + 1
      let reference = FileReference(url: url, lines: line...line)
      let copyLine =
        match.lineText.map { text in
          [
            item(.editorMenuCopyMatchedLine) { _ in
              AppPasteboard.copy(text.trimmingCharacters(in: .whitespaces))
            }
          ]
        } ?? []
      return ActionMenu.make([
        enterReferenceItems(reference) + copyLine + [copyReferenceItem(reference, path: path)]
      ])
    case .file:
      let collapse =
        projectSearch.isAnyExpanded
        ? [item(.editorCollapseAll) { $0.projectSearch.collapseAll() }] : []
      return ActionMenu.make([revealItems(url) + collapse, copyPathItems(url, relative: path)])
    }
  }
}
