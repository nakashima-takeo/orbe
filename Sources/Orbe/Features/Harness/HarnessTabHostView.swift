import AppKit
import SwiftUI

enum HarnessFaceChromeAction: Equatable {
  case scrollToTop
  case scrollToBottom
  case find
  case adjustTextZoom(HarnessTextZoom.Adjustment)
}

final class HarnessTabHostView: NSView {
  let translucency: ChromeTranslucency
  let linkHoverController = HarnessLinkHoverController()
  let fileDropView = HarnessFileDropView()
  var linkHover: LinkHoverOverlay?
  var windowObservers: [NSObjectProtocol] = []

  private var contentView: NSView
  private var hasInstalledContent = false

  var focusTarget: (() -> NSResponder?)?
  var isHostOverlayPresented: () -> Bool = { false }
  var onWindowCommand: (WindowCommand) -> Void = { _ in }
  var onHarnessKeyEquivalent: ((NSEvent) -> Bool)?
  var onHarnessFaceAction: ((HarnessFaceChromeAction) -> Bool)?
  var onHarnessKeyDown: ((NSEvent) -> Bool)?
  weak var streamModel: HarnessStreamModel? {
    didSet { streamModel?.attach(to: self) }
  }

  override var acceptsFirstResponder: Bool { true }

  init(translucency: ChromeTranslucency = ChromeTranslucency()) {
    self.translucency = translucency
    let placeholder = NSHostingView(rootView: HarnessPlaceholderView(translucency: translucency))
    contentView = placeholder
    super.init(frame: .zero)
    wantsLayer = true
    layer?.isOpaque = false
    install(placeholder)
    installFileDropView()
    wireLinkHoverController()
  }

  required init?(coder: NSCoder) { fatalError("not supported") }

  deinit {
    MainActor.assumeIsolated { detach() }
    let center = NotificationCenter.default
    for token in windowObservers {
      center.removeObserver(token)
    }
  }

  func detach() {
    streamModel?.composer.onPersistableDraftChange = nil
    streamModel?.cancelBackgroundWork()
    focusTarget = nil
    onHarnessKeyEquivalent = nil
    onHarnessFaceAction = nil
    onHarnessKeyDown = nil
  }

  func setContent(_ view: NSView) {
    contentView.removeFromSuperview()
    install(view)
    contentView = view
    hasInstalledContent = true
  }

  override func layout() {
    super.layout()
    layoutLinkHover()
  }

  override func viewDidHide() {
    super.viewDidHide()
    clearHoveredLink()
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if newWindow == nil {
      clearHoveredLink(detaching: true)
    }
    super.viewWillMove(toWindow: newWindow)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    updateLinkHoverWindowObservers()
  }

  func focus(in window: NSWindow) {
    streamModel?.refreshWorkingLocation()
    window.makeFirstResponder(focusTarget?() ?? self)
  }

  var focusIsInside: Bool {
    guard let responder = window?.firstResponder as? NSView else { return false }
    return responder === self || responder.isDescendant(of: self)
  }

  var ownsKeyRouting: Bool {
    !isHiddenOrHasHiddenAncestor && !isHostOverlayPresented() && focusIsInside
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    guard !isHidden, frame.contains(point) else { return nil }
    if !hasInstalledContent { return self }
    return super.hitTest(point)
  }

  override func mouseDown(with event: NSEvent) {
    guard let window else { return }
    focus(in: window)
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard ownsKeyRouting else { return super.performKeyEquivalent(with: event) }
    if let composing = IMEComposition.composingTextView(in: window),
      composing.isDescendant(of: self)
    {
      return super.performKeyEquivalent(with: event)
    }
    if onHarnessKeyEquivalent?(event) == true {
      return true
    }
    guard let action = Keybindings.chromeAction(for: event) else {
      return super.performKeyEquivalent(with: event)
    }
    switch action.scope {
    case .window(let command):
      onWindowCommand(command)
      return true
    case .faceLocal(let local):
      switch local {
      case .scrollToTop:
        return onHarnessFaceAction?(.scrollToTop) == true || super.performKeyEquivalent(with: event)
      case .scrollToBottom:
        return onHarnessFaceAction?(.scrollToBottom) == true
          || super.performKeyEquivalent(with: event)
      case .find:
        _ = onHarnessFaceAction?(.find)
        return true
      case .increaseFontSize:
        return adjustTextZoom(.increase)
      case .decreaseFontSize:
        return adjustTextZoom(.decrease)
      case .resetFontSize:
        return adjustTextZoom(.reset)
      case .saveDocument, .toggleEditorSidebar, .toggleEditorItemList:
        return true
      }
    }
  }

  private func adjustTextZoom(_ adjustment: HarnessTextZoom.Adjustment) -> Bool {
    _ = onHarnessFaceAction?(.adjustTextZoom(adjustment))
    return true
  }

  func handleLocalKeyDown(_ event: NSEvent) -> Bool {
    guard ownsKeyRouting else { return false }
    if let composing = IMEComposition.composingTextView(in: window),
      composing.isDescendant(of: self)
    {
      return false
    }
    return onHarnessKeyDown?(event) ?? false
  }

  override func keyDown(with event: NSEvent) {}

  private func install(_ view: NSView) {
    view.wantsLayer = true
    view.layer?.isOpaque = false
    view.frame = bounds
    view.autoresizingMask = [.width, .height]
    addSubview(view, positioned: .below, relativeTo: nil)
  }
}

private struct HarnessPlaceholderView: View {
  let translucency: ChromeTranslucency

  var body: some View {
    translucency.baseFill
      .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}
