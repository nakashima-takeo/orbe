import AppKit

extension EditorPaneView: RenderedDocumentHost {
  var rendered: RenderedDocument? {
    if case .rendered(let shown) = body { return shown }
    return nil
  }

  func prepareRendered(_ shown: RenderedDocument) {
    guard shown.prepareToShow() else { return }
    let holdsFocus = window?.firstResponder === self && heldListFocus == nil
    installBody(shown.view)
    placeBodySurfaces()
    if holdsFocus { window?.makeFirstResponder(focusTarget) }
  }

  func renderedMatchCountDidChange(selected: Int?, total: Int, limited: Bool) {
    findField.model?.updateCount(selected: selected, total: total, limited: limited)
  }

  func renderedContextMenu() -> NSMenu {
    guard rendered?.isSelectable == true else { return NSMenu() }
    return standardMenu([(.menuCopy, #selector(NSText.copy(_:)))])
  }

  func renderedViewDidFail(_ rendered: RenderedDocument) {
    group?.editor.setForm(.code, of: rendered.document.url)
  }
}
