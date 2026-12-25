import AppKit
import OrbeEditorCore

extension EditorPaneView {
  func bindEditedDocument() {
    let next = editedDocument
    guard next !== boundDocument else { return }
    if let previous = boundDocument { observe(previous, false) }
    boundDocument = next
    guard let next else { return }
    observe(next, true)
    projectSearch.documentDidShow(next)
  }

  private func observe(_ document: EditorDocument, _ on: Bool) {
    document.onSelectionChange =
      on
      ? { [weak self, unowned document] in
        guard let self else { return }
        search.selectionDidChange()
        occurrences.selectionDidChange()
        searchPlacedSelectionDidChange(in: document)
      } : nil
    document.onTextChange =
      on
      ? { [weak self, unowned document] edits in
        guard let self else { return }
        search.textDidChange(edits)
        rendered?.textDidChange()
        occurrences.textDidChange()
        projectSearch.documentDidEdit(document, edits)
      } : nil
    document.onAnalysis =
      on
      ? { [weak self] request, ranges in
        guard let self else { return }
        switch request {
        case .find(let needle): search.didFind(needle, ranges)
        case .selectionOccurrences: occurrences.didFindSelectionOccurrences(request, ranges)
        case .wordOccurrences: occurrences.didFindWordOccurrences(request, ranges)
        }
      } : nil
  }

  func focusDidChange() {
    DispatchQueue.main.async { [weak self] in
      guard let self, document != nil else { return }
      occurrences.focusDidChange(
        surfaceFocused: window?.firstResponder === focusTarget,
        insideFace: focusIsOnTextOrFindField)
      syncFindState()
    }
  }

  var focusIsOnTextOrFindField: Bool {
    if findField.isFocused { return true }
    guard document != nil, let responder = window?.firstResponder as? NSView else { return false }
    return responder === focusTarget
  }

  func syncFindState() {
    occurrences.findStateDidChange(
      needle: findField.model == nil ? nil : search.needle, fieldFocused: findField.isFocused)
  }

  var findGround: (matches: [NSRange], current: [NSRange]) {
    let find = search.ground
    var matches = find.matches
    var current = find.current.map { [$0] } ?? []
    if showsSearchPanel, let document {
      let project = projectSearch.ground(for: document)
      matches = RangeUnion.union(matches, project.ranges)
      if let selected = project.current { current = RangeUnion.union(current, [selected]) }
    }
    return (matches, current)
  }

  func pushFindGround() {
    let ground = findGround
    document?.surface.setHighlights(ground.matches, for: .findMatch)
    document?.surface.setHighlights(ground.current, for: .currentFindMatch)
  }
}
