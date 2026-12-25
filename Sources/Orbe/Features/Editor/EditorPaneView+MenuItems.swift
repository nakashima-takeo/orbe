import AppKit

/// 右クリックのメニューの項目。当てはまらない項目は出さない（薄い表示にするのは、本文の編集の項目と PR のコメントの「コピー」
/// だけ）。対象は項目を組む時点で決める。対象の実体や根が要る項目は、選ぶまでにそれが無くなっていたら、音を鳴らして
/// 拒否する。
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

  /// 端末に参照を入力（直下のタブが端末のとき）。
  func enterReferenceItems(_ reference: FileReference) -> [ActionMenu.Item] {
    guard underlayKind == .terminal else { return [] }
    return [item(.editorMenuEnterReferenceInTerminal) { $0.group?.onEnterReference?(reference) }]
  }

  /// 端末に参照を入力（`reference` のファイルの実体があるとき）。
  func enterExistingReferenceItems(_ reference: FileReference) -> [ActionMenu.Item] {
    Self.exists(reference.url) ? enterReferenceItems(reference) : []
  }

  /// ファイルを Files の画面で開く（リンクをたどった先が通常のファイルのとき）。`line` は 1 始まり。
  func openFileItems(_ url: URL, line: Int? = nil) -> [ActionMenu.Item] {
    openFileItems(url) { $0.open(url, as: .pinned, at: line.map { .pointed(.line($0)) }) }
  }

  func openFileItems(_ url: URL, _ open: @escaping (EditorPaneView) -> Void) -> [ActionMenu.Item] {
    guard Self.isRegularFile(url) else { return [] }
    return [
      item(.editorMenuOpenFile) {
        guard Self.isRegularFile(url) else { return NSSound.beep() }
        open($0)
      }
    ]
  }

  func openOnGitHubItems(_ url: URL?) -> [ActionMenu.Item] {
    guard let url else { return [] }
    return [item(.editorPrOpenOnGitHub) { $0.onOpenURL(url) }]
  }

  /// パスと行番号をコピー。
  func copyReferenceItem(_ reference: FileReference, path: String) -> ActionMenu.Item {
    item(.editorMenuCopyPathWithLine) { _ in AppPasteboard.copy(reference.text(path: path)) }
  }

  /// 差分を開く（根からの相対パス `path` に変更があるとき）。差分の対象は、変更の一覧の行と同じく git の綴りのパス。
  func openDiffItems(_ path: String?) -> [ActionMenu.Item] {
    guard let status = tree.status, let path = path.flatMap(status.gitPath(of:)),
      let entry = status.entries[path], let kind = ScmBodyRules.singleKind(of: entry)
    else { return [] }
    let key = EditorDiff.Key(root: tree.root, path: path, kind: kind)
    return [treeItem(.editorMenuOpenDiff) { $0.openScmDiff(key, .commit) }]
  }

  /// Finder に表示（実体があるとき）。
  func revealItems(_ url: URL) -> [ActionMenu.Item] {
    guard Self.exists(url) else { return [] }
    return [
      item(.editorMenuRevealInFinder) { _ in
        guard Self.exists(url) else { return NSSound.beep() }
        FinderReveal.show(url)
      }
    ]
  }

  /// パスをコピー（絶対パス）と、相対パスをコピー（根の下のとき）。
  func copyPathItems(_ url: URL, relative path: String?) -> [ActionMenu.Item] {
    let absolute = item(.editorMenuCopyPath) { _ in AppPasteboard.copy(url.path) }
    guard let path else { return [absolute] }
    return [absolute, item(.editorMenuCopyRelativePath) { _ in AppPasteboard.copy(path) }]
  }

  /// 新規ファイル・新規フォルダ（`directory` の直下）と、新しいタブで開く。挿し先は根からの相対パスなので、組んだときの
  /// ツリーと一緒に持ち、選ぶまでに根が変わっていれば拒否する。
  func folderItems(_ directory: String) -> [ActionMenu.Item] {
    let url = tree.url(of: directory)
    return [
      treeItem(.editorNewFile) { $0.beginNew(isDirectory: false, in: directory) },
      treeItem(.editorNewFolder) { $0.beginNew(isDirectory: true, in: directory) },
      item(.editorMenuOpenInNewTab) {
        guard Self.canEnter(url) else { return NSSound.beep() }
        $0.group?.onOpenTab?(url)
      },
    ]
  }

  /// 名前を変更・ゴミ箱に入れる（根からの相対パス `path`）。
  func moveItems(_ path: String, isDirectory: Bool) -> [ActionMenu.Item] {
    let url = tree.url(of: path)
    return [
      treeItem(.editorMenuRename) {
        guard Self.exists(url) else { return NSSound.beep() }
        $0.beginRename(path, isDirectory: isDirectory)
      },
      treeItem(.editorMenuMoveToTrash) {
        guard Self.exists(url) else { return NSSound.beep() }
        $0.group?.onMoveToTrash?(url)
      },
    ]
  }

  /// 今の根に効く項目。選ぶまでに根が変わっていれば拒否する。
  func treeItem(_ title: L10nKey, _ action: @escaping (EditorPaneView) -> Void)
    -> ActionMenu.Item
  {
    item(title) { [weak tree = self.tree] pane in
      guard pane.tree === tree else { return NSSound.beep() }
      action(pane)
    }
  }

  /// 今のソース管理パネルに効く項目。選ぶまでに根が変わっていれば拒否する（同じリポジトリの別の worktree では、同じ
  /// 相対パスが別のファイルを指す）。
  func scmItem(titled title: String, _ action: @escaping (EditorPaneView) -> Void)
    -> ActionMenu.Item
  {
    item(titled: title) { [weak scm = self.scm] pane in
      guard pane.scm === scm else { return NSSound.beep() }
      action(pane)
    }
  }

  /// `url` に何か在るか（リンク先の無いシンボリックリンクも在るものとする）。
  private static func exists(_ url: URL) -> Bool {
    (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
  }

  /// `url` が、リンクをたどった先で通常のファイルか。
  private static func isRegularFile(_ url: URL) -> Bool {
    var info = stat()
    return stat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
  }

  /// `url` が、作業フォルダにできるディレクトリか。
  private static func canEnter(_ url: URL) -> Bool {
    var isDirectory: ObjCBool = false
    return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
      && isDirectory.boolValue && FileManager.default.isExecutableFile(atPath: url.path)
  }
}
