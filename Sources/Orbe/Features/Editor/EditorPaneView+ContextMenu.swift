import AppKit
import OrbeEditorCore

extension EditorPaneView {
  func contextMenu(for target: SurfaceMenuTarget, on surface: (any TextSurface)?) -> NSMenu {
    switch target {
    case .zoneText:
      return standardMenu([(.menuCopy, #selector(NSText.copy(_:)))])
    case .field:
      return editingMenu
    case .body(let pressed):
      if let document {
        return ActionMenu.make([
          linkItems(pressed), editItems(pressed, in: document), searchItems(pressed, in: document),
          referenceItems(pressed, in: document),
        ])
      }
      return surface.flatMap { diffBodyMenu(pressed, on: $0) } ?? editingMenu
    }
  }

  private var editingMenu: NSMenu {
    standardMenu([
      (.menuCut, #selector(NSText.cut(_:))), (.menuCopy, #selector(NSText.copy(_:))),
      (.menuPaste, #selector(NSText.paste(_:))),
    ])
  }

  func standardMenu(_ items: [(title: L10nKey, action: Selector)]) -> NSMenu {
    let menu = NSMenu()
    for item in items {
      menu.addItem(
        withTitle: L10n.string(item.title, localization.language), action: item.action,
        keyEquivalent: "")
    }
    return menu
  }

  private func linkItems(_ pressed: SurfaceMenuTarget.Body) -> [ActionMenu.Item] {
    guard let raw = pressed.link else { return [] }
    return [
      item(.linkOpen) { $0.openLink(raw) },
      item(.linkCopy) { _ in AppPasteboard.copy(UntrustedLink(raw).visibleString) },
    ]
  }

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
    return enterReferenceItems(reference)
      + [copyReferenceItem(reference, path: path ?? document.url.path)] + openDiffItems(path)
  }

  func sendToFocus(_ action: Selector) {
    window?.firstResponder?.tryToPerform(action, with: nil)
  }
}
