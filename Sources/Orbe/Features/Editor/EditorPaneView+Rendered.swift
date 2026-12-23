import AppKit

/// 本体が整形表示のときの、pane との結び付き。
extension EditorPaneView: RenderedDocumentHost {
  /// 本体が整形表示なら、整形した文書。
  var rendered: RenderedDocument? {
    if case .rendered(let shown) = body { return shown }
    return nil
  }

  /// 整形表示に面を貸し、新しく借りたら本体に載せる。面が無い間にフォーカスを預かっていたなら、面へ移す。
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
    let menu = NSMenu()
    guard rendered?.isSelectable == true else { return menu }
    menu.addItem(
      withTitle: L10n.string(.menuCopy, localization.language), action: #selector(NSText.copy(_:)),
      keyEquivalent: "")
    return menu
  }

  func renderedViewDidFail(_ rendered: RenderedDocument) {
    group?.editor.setForm(.code, of: rendered.document.url)
  }
}
