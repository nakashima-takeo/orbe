import AppKit
import OrbeEditorCore

extension EditorPaneView {
  func wireSearch() {
    search.onCountChange = { [weak self] selected, total, limited in
      guard let self, finder === search else { return }
      findField.model?.updateCount(selected: selected, total: total, limited: limited)
    }
    search.onMatchesChange = { [weak self] in self?.pushFindGround() }
    search.onNeedleChange = { [weak self] in self?.syncFindState() }
  }

  func showSearch(seed given: String? = nil) {
    if let rendered, rendered.finder == nil {
      group?.editor.setForm(.code, of: rendered.document.url)
    }
    guard let finder else { return }
    let seed = given ?? searchSeed
    if let field = findField.model {
      if let seed {
        finder.seed(seed)
        field.needle = seed
      }
      findField.requestFocus()
      return
    }
    let field = findField.open()
    field.showsUnknownPosition = true
    field.onNeedleChange = { [weak self] needle in self?.finder?.setNeedle(needle) }
    field.onFocusChange = { [weak self] in self?.focusDidChange() }
    field.onNext = { [weak self] in self?.finder?.next() }
    field.onPrev = { [weak self] in self?.finder?.previous() }
    field.onClose = { [weak self] in self?.closeSearch() }
    syncFindState()
    if let seed {
      field.needle = seed
      finder.seed(seed)
    }
    findField.requestFocus()
  }

  private var searchSeed: String? {
    if let rendered { return rendered.selectedText.isEmpty ? nil : rendered.selectedText }
    guard let document else { return nil }
    let selection = document.surface.selectedRange
    guard selection.length > 0 else {
      return document.word(at: selection).map(document.text.substring)
    }
    return Self.singleLineText(of: selection, in: document)
  }

  static func singleLineText(of selection: NSRange, in document: EditorDocument) -> String? {
    guard selection.length > 0 else { return nil }
    let text = document.text.substring(selection)
    return text.contains(where: \.isNewline) ? nil : text
  }

  func closeSearch() {
    guard findField.model != nil else { return }
    if findField.isFocused { window?.makeFirstResponder(focusTarget) }
    search.close()
    rendered?.finder?.close()
    findField.close()
    syncFindState()
  }
}
