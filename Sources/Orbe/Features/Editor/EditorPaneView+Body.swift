import AppKit
import OrbeEditorCore

extension EditorPaneView {
  var document: EditorDocument? {
    if case .document(let shown) = body { return shown.document }
    return nil
  }

  var finder: (any EditorFinder)? {
    if let rendered { return rendered.finder }
    return document == nil ? nil : search
  }

  var editedDocument: EditorDocument? {
    document ?? rendered?.document ?? diffList?.editedDocument
  }

  func show(_ next: EditorBody) {
    guard !next.isSame(as: body) else { return }
    clearHoveredLink()
    let hadFocusInside = focusIsInBody
    let previousDocument = editedDocument
    let previousFinder = finder
    diffList?.clearLineSelection()
    transactSurfaces {
      unbind(body)
      body = next
      switch next {
      case .document(let shown):
        documentLook.apply(to: shown.document.surface)
        shown.placeHeldPosition()
        shown.document.surface.host = self
        installBody(shown.view)
      case .rendered(let shown):
        shown.host = self
      case .diff(let list):
        showDiff(list)
      case .pullRequestNotice, .empty: break
      }
      placeBodySurfaces()
    }
    layoutLinkHover()
    if finder == nil { closeSearch() }
    if finder !== previousFinder { finder?.seed(findField.model?.needle ?? "") }
    search.bind(document)
    occurrences.bind(document, focused: window?.firstResponder === focusTarget)
    bindEditedDocument()
    pushFindGround()
    refreshFace()
    needsLayout = true
    let keepsFindFocus = findField.isFocused && editedDocument === previousDocument
    if hadFocusInside, !keepsFindFocus, window?.firstResponder !== focusTarget {
      window?.makeFirstResponder(focusTarget)
    }
    updateDiffWatching()
  }

  func releaseBody() {
    clearHoveredLink()
    unbind(body)
    body = .empty
    search.bind(nil)
    occurrences.bind(nil, focused: false)
    bindEditedDocument()
    updateDiffWatching()
  }

  private func unbind(_ body: EditorBody) {
    switch body {
    case .document(let shown):
      shown.view.removeFromSuperview()
      shown.document.surface.setHighlights([], for: .findMatch)
      shown.document.surface.setHighlights([], for: .currentFindMatch)
    case .rendered(let shown):
      shown.release()
    case .diff(let list):
      hideDiff(list)
    case .pullRequestNotice, .empty: break
    }
  }
}
