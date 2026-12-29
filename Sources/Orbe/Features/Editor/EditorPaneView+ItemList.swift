import AppKit

extension EditorPaneView {
  func wireItemList() {
    itemListHost.isHidden = true
    itemList.list.isHidden = true
    itemList.onOpen = { [weak self] in self?.itemListDidOpen() }
    shell.toggleItemList = { [weak self] in self?.toggleItemList() }
    shell.keepOpen = { [weak self] in self?.keepCurrentOpen() }
    observeSearchFocus()
    shell.itemButtonFrameDidChange = { [weak self] frame in
      guard let self, frame != itemButtonFrame else { return }
      itemButtonFrame = frame
      if itemList.isOpen { needsLayout = true }
    }
    itemList.onClose = { [weak self] dismissal in self?.itemListDidClose(dismissal) }
    itemList.onResize = { [weak self] in self?.needsLayout = true }
  }

  var focusIsInItemList: Bool {
    guard let responder = window?.firstResponder as? NSView else { return false }
    return responder.isDescendant(of: itemList.list)
  }

  private func itemListDidOpen() {
    clearHoveredLink()
    popup.close(.otherOpened)
    endListFocusHold()
    let views: [NSView] = [itemListHost, itemList.list]
    if !belowBar.subviews.suffix(2).elementsEqual(views, by: ===) {
      for view in views {
        view.removeFromSuperview()
        view.autoresizingMask = []
        belowBar.addSubview(view)
      }
    }
    for view in views { view.isHidden = false }
    needsLayout = true
    layoutSubtreeIfNeeded()
    window?.makeFirstResponder(itemList.list.list)
  }

  private func itemListDidClose(_ dismissal: EditorDismissal) {
    containerDidClose(dismissal)
    if dismissal.returnsFocus { focusEditor() }
    itemListHost.isHidden = true
    guard focusIsInItemList else {
      itemList.list.isHidden = true
      return
    }
    DispatchQueue.main.async { [weak self] in
      guard let self, !itemList.isOpen else { return }
      itemList.list.isHidden = true
    }
  }

  var itemListRect: NSRect {
    let top = Theme.Layout.editorBar
    let width = min(Theme.Layout.editorItemListWidth, bounds.width)
    let left = min(max(0, itemButtonFrame?.minX ?? 0), bounds.width - width)
    let pad = Theme.Layout.editorItemListPad
    let rows = CGFloat(itemList.rowCount) * Theme.Layout.editorItemListRow
    let ceiling = max(0, bounds.height - top - Theme.Layout.editorItemListBottom)
    let height = min(rows + pad * 2 + Theme.Layout.editorItemListFooter, ceiling)
    return NSRect(x: left, y: top, width: width, height: height)
  }

  func layoutItemList() {
    guard itemList.isOpen else { return }
    let rect = itemListRect
    let margin = EditorItemListRoot.margin
    itemListHost.frame = rect.insetBy(dx: -margin, dy: -margin)
    let pad = Theme.Layout.editorItemListPad
    itemList.list.frame = NSRect(
      x: rect.minX + pad, y: rect.minY + pad, width: max(0, rect.width - pad * 2),
      height: max(0, rect.height - pad * 2 - Theme.Layout.editorItemListFooter))
  }

  func pressIsOnItemList(_ event: NSEvent) -> Bool {
    guard let hit = window?.contentView?.hitTest(event.locationInWindow) else { return false }
    if hit.isDescendant(of: itemList.list) || hit.isDescendant(of: itemListHost) {
      return true
    }
    guard hit.isDescendant(of: barHost) else { return false }
    let point = convert(event.locationInWindow, from: nil)
    return itemButtonFrame?.contains(point) == true
  }
}
