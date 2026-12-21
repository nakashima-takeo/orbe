import AppKit
import SwiftUI

/// Z=0 層（`GroupFacesView.tabFace`）に載るハーネスタブ専用 `NSView` ホスト。
/// 透過ウィンドウで背景を塞がないよう自身と子ビューの両方を非不透明レイヤとする。
final class HarnessTabHostView: NSView {
  let translucency: ChromeTranslucency
  let linkHoverController = HarnessLinkHoverController()
  var linkHover: LinkHoverOverlay?
  private var contentView: NSView
  private var hasInstalledContent = false
  private var windowObservers: [NSObjectProtocol] = []

  var installedContentView: NSView { contentView }
  var focusTarget: (() -> NSResponder?)?
  var isHostOverlayPresented: () -> Bool = { false }
  var onWindowCommand: (WindowCommand) -> Void = { _ in }
  var onHarnessKeyEquivalent: ((NSEvent) -> Bool)?
  var onHarnessKeyDown: ((NSEvent) -> Bool)?
  weak var streamModel: HarnessStreamModel?

  override var acceptsFirstResponder: Bool { true }

  init(translucency: ChromeTranslucency = ChromeTranslucency()) {
    self.translucency = translucency
    let placeholder = NSHostingView(rootView: HarnessPlaceholderView(translucency: translucency))
    contentView = placeholder
    super.init(frame: .zero)
    wantsLayer = true
    layer?.isOpaque = false
    linkHoverController.attach(to: self)
    install(placeholder)
  }

  required init?(coder: NSCoder) { fatalError("not supported") }

  deinit {
    windowObservers.forEach { NotificationCenter.default.removeObserver($0) }
  }

  /// 最小プレースホルダを実 UI ビューへ差し替える。
  func setContent(_ view: NSView) {
    contentView.removeFromSuperview()
    install(view)
    contentView = view
    hasInstalledContent = true
    if let overlay = linkHover {
      addSubview(overlay, positioned: .above, relativeTo: contentView)
    }
  }

  override func layout() {
    super.layout()
    syncLinkHoverOverlayFrame()
  }

  override func updateTrackingAreas() {
    trackingAreas.forEach { removeTrackingArea($0) }
    super.updateTrackingAreas()
    addTrackingArea(
      NSTrackingArea(
        rect: .zero,
        options: [
          .mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect,
        ],
        owner: self, userInfo: nil))
  }

  override func mouseMoved(with event: NSEvent) {
    linkHoverController.handlePointerMove(at: event.locationInWindow)
  }

  override func mouseEntered(with event: NSEvent) {
    linkHoverController.handlePointerMove(at: event.locationInWindow)
  }

  override func cursorUpdate(with event: NSEvent) {
    let windowPoint =
      event.type == .cursorUpdate
      ? (window?.mouseLocationOutsideOfEventStream ?? event.locationInWindow)
      : event.locationInWindow
    linkHoverController.handlePointerMove(at: windowPoint)
  }

  override func mouseExited(with event: NSEvent) {
    linkHoverController.clear(restoreCursor: true)
  }

  override func viewDidHide() {
    super.viewDidHide()
    clearHoveredLink()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    rewireWindowObservers()
    if window == nil {
      teardownLinkHover()
    }
  }

  private func rewireWindowObservers() {
    windowObservers.forEach { NotificationCenter.default.removeObserver($0) }
    windowObservers = []
    guard let win = window else { return }
    let center = NotificationCenter.default
    windowObservers = [
      center.addObserver(
        forName: NSWindow.didResignKeyNotification, object: win, queue: .main
      ) { [weak self] _ in self?.clearHoveredLink() },
      center.addObserver(
        forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
      ) { [weak self] _ in self?.clearHoveredLink() },
    ]
  }

  /// タブ選択・クリックでの焦点の着地。作業場所（フォルダ・ブランチ）もこの契機で読み直す。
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

  /// プレースホルダ表示中はクリックを自身へ回収し、焦点復帰を保証する。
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
    switch action.harnessRouting {
    case .window(let command):
      onWindowCommand(command)
      return true
    case .block:
      return true
    case .passthrough:
      return super.performKeyEquivalent(with: event)
    }
  }

  /// `OrbeWindow.sendEvent` の非変換時 `.keyDown` から呼ばれるハーネス単一関門キー裁定入口。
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
    addSubview(view)
  }
}

private struct HarnessPlaceholderView: View {
  let translucency: ChromeTranslucency

  var body: some View {
    translucency.baseFill
      .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}
