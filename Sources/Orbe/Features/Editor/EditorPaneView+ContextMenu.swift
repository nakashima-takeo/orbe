import AppKit
import OrbeEditorCore

/// 本文の面の右クリックのメニュー。面は押した所の事実だけを渡し、項目を決めるのはここだけ。サービスは AppKit が開くときに
/// 足す。
extension EditorPaneView {
  func contextMenu(for target: SurfaceMenuTarget) -> NSMenu {
    switch target {
    case .zoneText:
      return standardMenu([(.menuCopy, #selector(NSText.copy(_:)))])
    case .field:
      return editingMenu
    case .body(let pressed):
      guard let document else { return editingMenu }
      return ActionMenu.make([
        linkItems(pressed), editItems(pressed, in: document), searchItems(pressed, in: document),
        referenceItems(pressed, in: document),
      ])
    }
  }

  /// カット・コピー・ペースト。
  private var editingMenu: NSMenu {
    standardMenu([
      (.menuCut, #selector(NSText.cut(_:))), (.menuCopy, #selector(NSText.copy(_:))),
      (.menuPaste, #selector(NSText.paste(_:))),
    ])
  }

  /// 標準の操作の項目だけのメニュー（target を持たず焦点の面へ届き、有効かは面が答える）。
  private func standardMenu(_ items: [(title: L10nKey, action: Selector)]) -> NSMenu {
    let menu = NSMenu()
    for item in items {
      menu.addItem(
        withTitle: L10n.string(item.title, localization.language), action: item.action,
        keyEquivalent: "")
    }
    return menu
  }

  // MARK: - Files の本文

  private func linkItems(_ pressed: SurfaceMenuTarget.Body) -> [ActionMenu.Item] {
    guard let raw = pressed.link else { return [] }
    return [
      item(.linkOpen) { $0.openLink(raw) },
      item(.linkCopy) { _ in AppPasteboard.copy(UntrustedLink(raw).visibleString) },
    ]
  }

  /// 選択が空なら、⌘C・⌘X が行全体に効くのと違って、カットとコピーは無効。
  private func editItems(_ pressed: SurfaceMenuTarget.Body, in document: EditorDocument)
    -> [ActionMenu.Item]
  {
    let selects = pressed.selection.length > 0
    return [
      item(.menuCut, isEnabled: selects && document.surface.isEditable) {
        $0.sendToFocus(#selector(NSText.cut(_:)))
      },
      item(.menuCopy, isEnabled: selects) { $0.sendToFocus(#selector(NSText.copy(_:))) },
      item(.menuPaste, isEnabled: pressed.canPaste) {
        $0.sendToFocus(#selector(NSText.paste(_:)))
      },
    ]
  }

  /// 検索する文字列は、1 行以内の選択か、「同じ文字列をすべて選択」が選ぶのと同じ語。
  private func searchItems(_ pressed: SurfaceMenuTarget.Body, in document: EditorDocument)
    -> [ActionMenu.Item]
  {
    guard pressed.link == nil, !pressed.isOnLineNumbers else { return [] }
    let selected = Self.singleLineText(of: pressed.selection, in: document)
    guard let needle = selected ?? pressed.word.map(document.text.substring) else { return [] }
    var items = [item(.editorMenuFindInFile) { $0.showSearch(seed: needle) }]
    if let selected {
      items.append(item(.editorMenuFindInProject) { $0.showProjectSearch(seed: selected) })
    }
    items.append(
      item(.editorMenuSelectAllOccurrences) { [weak document] _ in
        document?.surface.selectAllOccurrences()
      })
    return items
  }

  private func referenceItems(_ pressed: SurfaceMenuTarget.Body, in document: EditorDocument)
    -> [ActionMenu.Item]
  {
    let reference = FileReference(
      url: document.url, lines: pressed.rows.lowerBound + 1...pressed.rows.upperBound + 1)
    let path = tree.relativePath(of: document.url)
    var items: [ActionMenu.Item] = []
    if underlayKind == .terminal {
      items.append(
        item(.editorMenuEnterReferenceInTerminal) { $0.group?.onEnterReference?(reference) })
    }
    items.append(
      item(.editorMenuCopyPathWithLine) { _ in
        AppPasteboard.copy(reference.text(path: path ?? document.url.path))
      })
    if let path, let entry = tree.status?.entries[path],
      let kind = ScmBodyRules.singleKind(of: entry)
    {
      let key = EditorDiff.Key(root: tree.root, path: path, kind: kind)
      items.append(item(.editorMenuOpenDiff) { $0.openScmDiff(key, .commit) })
    }
    return items
  }

  private func item(
    _ title: L10nKey, isEnabled: Bool = true, _ action: @escaping (EditorPaneView) -> Void
  ) -> ActionMenu.Item {
    ActionMenu.Item(L10n.string(title, localization.language), isEnabled) { [weak self] in
      guard let self else { return }
      action(self)
    }
  }

  /// 標準の操作 `action` を、窓の first responder から responder chain へ送る。
  private func sendToFocus(_ action: Selector) {
    window?.firstResponder?.tryToPerform(action, with: nil)
  }
}
