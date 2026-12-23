import AppKit

/// 主窓。焦点の入力欄が日本語入力の変換中なら、届いたキーを欄のキー処理に通さず入力欄（IME）へ直に渡す。
///
/// AppKit は keyDown を、窓の `performKeyEquivalent` とメニューに回してから `sendEvent` へ渡す。⌘ キーの受け手はその段で
/// 決まるので、ここに来るのは受け手の無かったキーだけ。SwiftUI の `.onKeyPress` は `super.sendEvent` の先で（祖先から順に）
/// 配られるため、ここで止めれば変換中のキーはどの handler にも届かない。テストが継承して振る舞いを差し替える境界なので
/// final にしない。
class OrbeWindow: NSWindow {
  /// `makeFirstResponder(_:)` 成立後に実 first responder が変化したときの通知。
  /// 再帰を防ぐため、受け手は見た目と復帰記憶の更新のみを行い `makeFirstResponder` を呼ばない。
  var onFirstResponderChange: ((NSResponder?) -> Void)?

  /// キービュー循環（`Tab` / `Shift+Tab`）での進入を禁止するサブツリーを返す。
  /// 非 `nil` の間（前面ホストオーバーレイ表示中など）は、そのサブツリー配下へ移動するキービュー遷移を抑止する。
  var keyViewBlockedSubtree: (() -> NSView?)?

  /// 非変換時の `.keyDown` を `super.sendEvent` より前に受ける最小フック。`true` で消費する。
  var onKeyDown: ((NSEvent) -> Bool)?

  /// `.leftMouseDown` の `super.sendEvent` 直前に呼ばれ、完了後に実行する後処理クロージャを返す最小フック。
  var onWillLeftMouseDown: ((NSEvent) -> (() -> Void)?)?

  /// `.flagsChanged` を `super.sendEvent` より前に受ける最小フック。
  var onFlagsChanged: ((NSEvent) -> Void)?

  /// フレームを変えた直後の通知。`windowDidResize` より早く届くので、フレームに追従する子ウィンドウが遅れない。
  var onFrameChange: (() -> Void)?

  /// `super.sendEvent(_:)` が現在配送中のイベント（配送外は `nil`）。
  /// `NSApp.currentEvent` と異なり合成イベント配送でも配送中の実イベントを返す。
  private(set) var dispatchingEvent: NSEvent?

  private var makeFirstResponderDepth = 0
  private weak var outerPreviousResponder: NSResponder?
  private weak var outerPreviousFieldEditorHost: NSView?

  /// 主窓の大きさとスタイルで作る。
  convenience init() {
    self.init(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 500),
      styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
      backing: .buffered,
      defer: false
    )
  }

  /// Orbe を前面に出す。主窓にキー入力を受けさせるにはアプリごと前面にするしかないので、アプリを前面にしてから窓を key にして最前面へ出す。
  func bringToFront() {
    NSApp.activate(ignoringOtherApps: true)
    makeKeyAndOrderFront(nil)
  }

  override func setFrame(_ frameRect: NSRect, display flag: Bool) {
    super.setFrame(frameRect, display: flag)
    onFrameChange?()
  }

  override func setFrame(_ frameRect: NSRect, display displayFlag: Bool, animate animateFlag: Bool)
  {
    super.setFrame(frameRect, display: displayFlag, animate: animateFlag)
    onFrameChange?()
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
