import AppKit

class OrbeWindow: NSWindow {
  var onFirstResponderChange: ((NSResponder?) -> Void)?

  var keyViewBlockedSubtree: (() -> NSView?)?

  var onKeyDown: ((NSEvent) -> Bool)?

  var onWillLeftMouseDown: ((NSEvent) -> (() -> Void)?)?

  var onFlagsChanged: ((NSEvent) -> Void)?

  private(set) var dispatchingEvent: NSEvent?

  private(set) var hasBeenOpened = false

  private var makeFirstResponderDepth = 0
  private weak var outerPreviousResponder: NSResponder?
  private weak var outerPreviousFieldEditorHost: NSView?

  convenience init() {
    self.init(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 500),
      styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
      backing: .buffered,
      defer: false
    )
  }

  var isOpen: Bool { isVisible && !NSApp.isHidden }

  func bringToFront() {
    hasBeenOpened = true
    NSApp.unhideWithoutActivation()
    NSApp.activate(ignoringOtherApps: true)
    makeKeyAndOrderFront(nil)
  }

  @discardableResult
  override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
    if makeFirstResponderDepth == 0 {
      outerPreviousResponder = firstResponder
      outerPreviousFieldEditorHost = Self.fieldEditorHost(of: firstResponder)
    }
    makeFirstResponderDepth += 1
    let changed = super.makeFirstResponder(responder)
    makeFirstResponderDepth -= 1
    if makeFirstResponderDepth == 0 {
      let previous = outerPreviousResponder
      let previousHost = outerPreviousFieldEditorHost
      outerPreviousResponder = nil
      outerPreviousFieldEditorHost = nil
      let currentHost = Self.fieldEditorHost(of: firstResponder)
      if firstResponder !== previous || currentHost !== previousHost {
        onFirstResponderChange?(firstResponder)
      }
    }
    return changed
  }

  override func selectKeyView(following view: NSView) {
    guard allowKeyViewTransition(from: view, following: true) else { return }
    super.selectKeyView(following: view)
  }

  override func selectKeyView(preceding view: NSView) {
    guard allowKeyViewTransition(from: view, following: false) else { return }
    super.selectKeyView(preceding: view)
  }

  override func selectNextKeyView(_ sender: Any?) {
    guard allowKeyViewTransition(from: firstResponder as? NSView, following: true) else { return }
    super.selectNextKeyView(sender)
  }

  override func selectPreviousKeyView(_ sender: Any?) {
    guard allowKeyViewTransition(from: firstResponder as? NSView, following: false) else { return }
    super.selectPreviousKeyView(sender)
  }

  private func allowKeyViewTransition(from origin: NSView?, following: Bool) -> Bool {
    guard let blocked = keyViewBlockedSubtree?() else { return true }
    let start = origin.map { Self.fieldEditorHost(of: $0) ?? $0 }
    guard let candidate = nextKeyViewCandidate(from: start, following: following) else {
      return false
    }
    return candidate !== blocked && !candidate.isDescendant(of: blocked)
  }

  private func nextKeyViewCandidate(from start: NSView?, following: Bool) -> NSView? {
    if let start {
      return following ? start.nextValidKeyView : start.previousValidKeyView
    }
    if let initial = initialFirstResponder {
      if initial.acceptsFirstResponder { return initial }
      return following ? initial.nextValidKeyView : initial.previousValidKeyView
    }
    return following ? contentView?.nextValidKeyView : contentView?.previousValidKeyView
  }

  private static func fieldEditorHost(of responder: NSResponder?) -> NSView? {
    guard let textView = responder as? NSTextView, textView.isFieldEditor else { return nil }
    return textView.delegate as? NSView
  }

  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown {
      if let composing = IMEComposition.composingTextView(in: self) {
        composing.keyDown(with: event)
        return
      }
      if onKeyDown?(event) == true {
        return
      }
    }
    if event.type == .flagsChanged {
      onFlagsChanged?(event)
    }
    if event.type == .leftMouseDown {
      let postAction = onWillLeftMouseDown?(event)
      let previousEvent = dispatchingEvent
      dispatchingEvent = event
      super.sendEvent(event)
      dispatchingEvent = previousEvent
      postAction?()
      return
    }
    let previousEvent = dispatchingEvent
    dispatchingEvent = event
    defer { dispatchingEvent = previousEvent }
    super.sendEvent(event)
  }
}
