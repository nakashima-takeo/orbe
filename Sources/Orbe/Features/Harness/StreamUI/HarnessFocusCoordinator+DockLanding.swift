import AppKit

extension HarnessFocusCoordinator {
  enum PendingAutoDockResult {
    case notPending
    case aborted
    case waitingMount
    case land(HarnessInquiryFocusView)
  }

  func focusInquiryDock(in hostView: HarnessTabHostView?) {
    preferInquiryDock(otherInput: false)
    applyFocusIfOwned(dockFocusView, in: hostView)
  }

  func landOnDockPrompt(in hostView: HarnessTabHostView?) {
    clearPendingComposerFocus()
    guard !holdsSearchFocus(in: hostView) else { return }
    preferInquiryDock(otherInput: false)
    guard let hostView, hostView.ownsKeyRouting, let window = hostView.window else { return }
    let target: NSResponder = (dockFocusView?.window != nil ? dockFocusView : nil) ?? hostView
    evacuateResponder(to: target, fallback: hostView, in: window)
  }

  func focusDockOther(in hostView: HarnessTabHostView?) {
    preferInquiryDock(otherInput: true)
    applyFocusIfOwned(dockOtherTextView, in: hostView)
  }

  func resolvePendingAutoDockLanding(context: FocusResolutionContext) -> PendingAutoDockResult {
    guard pendingAutoDockLanding else { return .notPending }
    let canLand =
      context.hasDockPrompt
      && !context.showsComposerInput
      && context.isComposerDraftEmpty
      && !context.isComposerComposing
      && !context.hasActiveHarnessTextSelection
    guard canLand else {
      clearPendingAutoDockLanding()
      return .aborted
    }
    guard let dock = dockFocusView, dock.window != nil else {
      return .waitingMount
    }
    preferInquiryDock(otherInput: false)
    return .land(dock)
  }

  func applyPendingDockFocusIfOwned(
    in hostView: HarnessTabHostView?,
    context: FocusResolutionContext
  ) {
    guard let hostView, hostView.ownsKeyRouting else { return }
    switch resolvePendingAutoDockLanding(context: context) {
    case .land(let dock):
      applyFocusIfOwned(dock, in: hostView)
      return
    case .aborted, .waitingMount:
      return
    case .notPending:
      break
    }
    guard context.hasDockPrompt, preferredRegion == .inquiryDock else { return }
    if prefersOtherInput, !context.isOtherInputAvailable {
      prefersOtherInput = false
    }
    guard let target = resolveDockFocusTarget(isOtherInputAvailable: context.isOtherInputAvailable)
    else {
      return
    }
    applyFocusIfOwned(target, in: hostView)
  }

  func applyPendingDockOtherFocusIfOwned(
    in hostView: HarnessTabHostView?,
    hasDockPrompt: Bool,
    isOtherInputAvailable: Bool
  ) {
    guard hasDockPrompt, preferredRegion == .inquiryDock,
      prefersOtherInput, isOtherInputAvailable,
      let other = dockOtherTextView, other.window != nil
    else { return }
    applyFocusIfOwned(other, in: hostView)
  }

  static func hasActiveTextSelection(_ responder: NSResponder?) -> Bool {
    if let textView = responder as? NSTextView {
      return textView.selectedRanges.contains { $0.rangeValue.length > 0 }
    }
    if let view = responder as? NSView {
      if let ranges = view.accessibilitySelectedTextRanges(),
        ranges.contains(where: { $0.rangeValue.length > 0 })
      {
        return true
      }
      return view.accessibilitySelectedTextRange().length > 0
    }
    return false
  }

  static func hasActiveHarnessTextSelection(in hostView: HarnessTabHostView?) -> Bool {
    guard let hostView, hostView.focusIsInside else { return false }
    return hasActiveTextSelection(hostView.window?.firstResponder)
  }

  func hasActiveTextSelection(
    for event: NSEvent?,
    responderKind: ResponderKind,
    in hostView: HarnessTabHostView?
  ) -> Bool {
    if let window = event?.window ?? hostView?.window {
      return Self.hasActiveTextSelection(window.firstResponder)
    }
    switch responderKind {
    case .composer:
      return Self.hasActiveTextSelection(composerTextView)
    case .dockOther:
      return Self.hasActiveTextSelection(dockOtherTextView)
    case .search:
      return Self.hasActiveTextSelection(searchTextView)
    case .dock, .host, .other:
      return false
    }
  }

  func resolveFocusTarget(context: FocusResolutionContext) -> NSResponder? {
    if pendingSearchFocus, let field = searchTextView, field.window != nil {
      return field
    }
    switch resolvePendingAutoDockLanding(context: context) {
    case .land(let dock):
      return dock
    case .waitingMount:
      return nil
    case .aborted, .notPending:
      break
    }
    if context.hasDockPrompt, preferredRegion == .inquiryDock {
      return resolveDockFocusTarget(isOtherInputAvailable: context.isOtherInputAvailable)
    }
    if context.canCompose, context.showsComposerInput,
      let composer = composerTextView, composer.window != nil
    {
      return prepareComposerForFocus(composer)
    }
    if context.hasDockPrompt, !(context.canCompose && context.showsComposerInput),
      !context.hasActiveHarnessTextSelection,
      let dock = dockFocusView, dock.window != nil
    {
      return dock
    }
    return nil
  }

  func applyComposeLandingIfOwned(
    in hostView: HarnessTabHostView?,
    context: FocusResolutionContext
  ) {
    guard context.canCompose || context.hasDockPrompt,
      let hostView, hostView.ownsKeyRouting,
      let window = hostView.window, window.firstResponder === hostView
    else { return }
    guard let target = resolveFocusTarget(context: context) else { return }
    window.makeFirstResponder(target)
  }
}
