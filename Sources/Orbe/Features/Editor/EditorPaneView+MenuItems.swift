import AppKit

extension EditorPaneView {
  func item(
    _ title: L10nKey, isEnabled: Bool = true, _ action: @escaping (EditorPaneView) -> Void
  ) -> ActionMenu.Item {
    item(titled: L10n.string(title, localization.language), isEnabled: isEnabled, action)
  }

  func item(
    titled title: String, isEnabled: Bool = true, _ action: @escaping (EditorPaneView) -> Void
  ) -> ActionMenu.Item {
    ActionMenu.Item(title, isEnabled) { [weak self] in
      guard let self else { return }
      action(self)
    }
  }

  func enterReferenceItems(_ reference: FileReference) -> [ActionMenu.Item] {
    guard underlayKind == .terminal else { return [] }
    return [item(.editorMenuEnterReferenceInTerminal) { $0.faces?.onEnterReference?(reference) }]
  }

  func enterExistingReferenceItems(_ reference: FileReference) -> [ActionMenu.Item] {
    Self.exists(reference.url) ? enterReferenceItems(reference) : []
  }

  func openFileItems(_ url: URL, line: Int? = nil) -> [ActionMenu.Item] {
    openFileItems(url) { $0.open(url, as: .pinned, at: line.map { .pointed(.line($0)) }) }
  }

  func openFileItems(_ url: URL, _ open: @escaping (EditorPaneView) -> Void) -> [ActionMenu.Item] {
    guard Self.isRegularFile(url) else { return [] }
    return [
      item(.editorMenuOpenFile) {
        guard Self.isRegularFile(url) else { return SystemBeep.ring() }
        open($0)
      }
    ]
  }

  func openOnGitHubItems(_ url: URL?) -> [ActionMenu.Item] {
    guard let url else { return [] }
    return [item(.editorPrOpenOnGitHub) { $0.onOpenURL(url) }]
  }

  func copyReferenceItem(_ reference: FileReference, path: String) -> ActionMenu.Item {
    item(.editorMenuCopyPathWithLine) { _ in AppPasteboard.copy(reference.text(path: path)) }
  }

  func openDiffItems(_ path: String?) -> [ActionMenu.Item] {
    guard let status = tree.status, let path = path.flatMap(status.gitPath(of:)),
      let entry = status.entries[path], let kind = ScmBodyRules.singleKind(of: entry)
    else { return [] }
    let key = EditorDiff.Key(root: tree.root, path: path, kind: kind)
    return [treeItem(.editorMenuOpenDiff) { $0.openScmDiff(key, .commit) }]
  }

  func revealItems(_ url: URL) -> [ActionMenu.Item] {
    guard Self.exists(url) else { return [] }
    return [
      item(.editorMenuRevealInFinder) { _ in
        guard Self.exists(url) else { return SystemBeep.ring() }
        FinderReveal.show(url)
      }
    ]
  }

  func copyPathItems(_ url: URL, relative path: String?) -> [ActionMenu.Item] {
    let absolute = item(.editorMenuCopyPath) { _ in AppPasteboard.copy(url.path) }
    guard let path else { return [absolute] }
    return [absolute, item(.editorMenuCopyRelativePath) { _ in AppPasteboard.copy(path) }]
  }

  func folderItems(_ directory: String) -> [ActionMenu.Item] {
    let url = tree.url(of: directory)
    return [
      treeItem(.editorNewFile) { $0.beginNew(isDirectory: false, in: directory) },
      treeItem(.editorNewFolder) { $0.beginNew(isDirectory: true, in: directory) },
      item(.editorMenuOpenInNewTab) {
        guard Self.canEnter(url) else { return SystemBeep.ring() }
        $0.faces?.onOpenTab?(url)
      },
    ]
  }

  func moveItems(_ path: String, isDirectory: Bool) -> [ActionMenu.Item] {
    let url = tree.url(of: path)
    return [
      treeItem(.editorMenuRename) {
        guard Self.exists(url) else { return SystemBeep.ring() }
        $0.beginRename(path, isDirectory: isDirectory)
      },
      treeItem(.editorMenuMoveToTrash) {
        guard Self.exists(url) else { return SystemBeep.ring() }
        $0.faces?.onMoveToTrash?(url)
      },
    ]
  }

  func treeItem(_ title: L10nKey, _ action: @escaping (EditorPaneView) -> Void)
    -> ActionMenu.Item
  {
    item(title) { [weak tree = self.tree] pane in
      guard pane.tree === tree else { return SystemBeep.ring() }
      action(pane)
    }
  }

  func scmItem(titled title: String, _ action: @escaping (EditorPaneView) -> Void)
    -> ActionMenu.Item
  {
    item(titled: title) { [weak scm = self.scm] pane in
      guard pane.scm === scm else { return SystemBeep.ring() }
      action(pane)
    }
  }

  private static func exists(_ url: URL) -> Bool {
    (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
  }

  private static func isRegularFile(_ url: URL) -> Bool {
    var info = stat()
    return stat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
  }

  private static func canEnter(_ url: URL) -> Bool {
    var isDirectory: ObjCBool = false
    return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
      && isDirectory.boolValue && FileManager.default.isExecutableFile(atPath: url.path)
  }
}
