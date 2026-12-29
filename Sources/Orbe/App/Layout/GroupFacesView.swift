import AppKit
import QuartzCore

final class GroupFacesView: NSView {
  enum TabFace {
    case terminal(SurfaceScrollView)
    case harness(HarnessTabHostView)

    var view: NSView {
      switch self {
      case .terminal(let terminal): terminal
      case .harness(let host): host
      }
    }

    var underlayKind: EditorUnderlayKind {
      switch self {
      case .terminal: .terminal
      case .harness: .harness
      }
    }

    func isSame(as other: TabFace?) -> Bool {
      guard let other else { return false }
      return view === other.view
    }
  }

  let editor: EditorPaneView
  private(set) var tabFaces: [TabFace] = []
  private(set) var shownFace: TabFace?
  private let tabFace = NSView()
  private let editorFace = NSView()

  private enum Fade {
    case editorFace
    case belowBar
  }

  enum Mode {
    case tab
    case editor
    case peek
  }

  private(set) var mode = Mode.tab
  var isEditorOpen: Bool { mode != .tab }
  private var fade: Fade?
  var isFading: Bool { fade != nil }
  private var fadeGeneration = 0

  var reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

  override var isFlipped: Bool { true }

  init(editor: EditorPaneView) {
    self.editor = editor
    super.init(frame: .zero)
    wantsLayer = true
    editorFace.wantsLayer = true
    tabFace.clipsToBounds = true
    editor.autoresizingMask = []
    editorFace.addSubview(editor)
    for view in [tabFace, editorFace] {
      view.autoresizingMask = []
      addSubview(view)
    }
    applyFaces()
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(accessibilityDisplayOptionsDidChange),
      name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
  }
  required init?(coder: NSCoder) { fatalError("not supported") }

  @objc private func accessibilityDisplayOptionsDidChange() {
    reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
  }

  func configure(
    translucency: ChromeTranslucency, localization: LocalizationStore,
    fontResolver: ChromeFontResolver, sidebar: EditorSidebarState
  ) {
    editor.configure(
      translucency: translucency, localization: localization, fontResolver: fontResolver,
      sidebar: sidebar)
  }

  func add(face: TabFace) {
    guard !tabFaces.contains(where: { $0.isSame(as: face) }) else { return }
    tabFaces.append(face)
    let view = face.view
    view.isHidden = true
    view.autoresizingMask = []
    view.frame = bounds
    view.layoutSubtreeIfNeeded()
    tabFace.addSubview(view)
    syncRendering()
  }

  func remove(face: TabFace) {
    tabFaces.removeAll { $0.isSame(as: face) }
    if face.isSame(as: shownFace) { shownFace = nil }
    let view = face.view
    guard view.superview === tabFace else { return }
    view.removeFromSuperview()
    if case .terminal(let terminal) = face {
      terminal.surfaceView.wantsRendering = false
    }
  }

  func show(face: TabFace) {
    guard !face.isSame(as: shownFace), tabFaces.contains(where: { $0.isSame(as: face) }) else {
      return
    }
    if let previous = shownFace {
      clearHoveredLink(in: previous, detaching: true)
      previous.view.isHidden = true
    }
    shownFace = face
    face.view.isHidden = false
    editor.underlayKind = face.underlayKind
    syncRendering()
  }

  private func syncRendering() {
    let visible = !isHiddenOrHasHiddenAncestor
    for item in tabFaces {
      switch item {
      case .terminal(let terminal):
        terminal.surfaceView.wantsRendering = visible && item.isSame(as: shownFace)
      case .harness:
        break
      }
    }
  }

  func clearAllHoveredLinks(detaching: Bool) {
    for face in tabFaces {
      clearHoveredLink(in: face, detaching: detaching)
    }
    editor.clearHoveredLink()
  }

  private func clearHoveredLink(in face: TabFace, detaching: Bool) {
    switch face {
    case .terminal(let terminal):
      terminal.surfaceView.clearHoveredLink(detaching: detaching)
    case .harness(let host):
      host.clearHoveredLink(detaching: detaching)
    }
  }

  override func viewDidHide() {
    super.viewDidHide()
    clearAllHoveredLinks(detaching: true)
    syncRendering()
  }

  override func viewDidUnhide() {
    super.viewDidUnhide()
    syncRendering()
  }

  override func layout() {
    super.layout()
    for view in [editorFace] + tabFaces.map(\.view) where view.frame != bounds {
      view.frame = bounds
    }
    placeTabFace()
    if editor.superview === editorFace, editor.frame != bounds { editor.frame = bounds }
  }

  private func placeTabFace() {
    let bar = mode == .peek || fade == .belowBar ? min(Theme.Layout.editorBar, bounds.height) : 0
    let frame = NSRect(x: 0, y: bar, width: bounds.width, height: bounds.height - bar)
    if tabFace.frame != frame { tabFace.frame = frame }
  }

  func show(_ next: Mode, animated: Bool) {
    guard next != mode else { return }
    if next != .tab, let shownFace {
      clearHoveredLink(in: shownFace, detaching: true)
    }
    let previous = mode
    if previous == .editor {
      editor.clearHoveredLink()
    }
    mode = next
    if next == .peek { showArrowPointer() }
    let target: Fade? =
      switch (previous, next) {
      case (.tab, .editor), (.editor, .tab): .editorFace
      case (.editor, .peek), (.peek, .editor): .belowBar
      default: nil
      }
    fadeGeneration += 1
    let layer = target.flatMap(fadeLayer)
    let from = layer.map { $0.presentation()?.opacity ?? $0.opacity }
    for face in [Fade.editorFace, .belowBar] {
      fadeLayer(face)?.removeAnimation(forKey: Self.fadeKey)
    }
    guard animated, window != nil, !isHiddenOrHasHiddenAncestor, !reduceMotion, let layer, let from
    else {
      fade = nil
      applyFaces()
      return
    }
    fade = target
    applyFaces()
    let generation = fadeGeneration
    let animation = CABasicAnimation(keyPath: "opacity")
    animation.fromValue = from
    animation.toValue = Float(
      target == .editorFace ? editorFace.alphaValue : editor.belowBar.alphaValue)
    animation.duration = target == .belowBar ? Theme.Motion.quick : Theme.Motion.base
    let ease = Theme.Motion.easing
    animation.timingFunction = CAMediaTimingFunction(
      controlPoints: Float(ease.p1.x), Float(ease.p1.y), Float(ease.p2.x), Float(ease.p2.y))
    CATransaction.begin()
    CATransaction.setCompletionBlock { [weak self] in
      guard let self, generation == fadeGeneration else { return }
      fade = nil
      applyFaces()
    }
    layer.add(animation, forKey: Self.fadeKey)
    CATransaction.commit()
  }

  private static let fadeKey = "editorFade"

  private func fadeLayer(_ face: Fade) -> CALayer? {
    switch face {
    case .editorFace: editorFace.layer
    case .belowBar: editor.belowBar.layer
    }
  }

  private func applyFaces() {
    editorFace.alphaValue = mode == .tab ? 0 : 1
    editor.belowBar.alphaValue = mode == .peek ? 0 : 1
    editorFace.isHidden = mode == .tab && fade == nil
    tabFace.isHidden = mode == .editor && fade == nil
    editor.isPeeking = mode == .peek
    placeTabFace()
  }

  private func showArrowPointer() {
    guard let window, window.isKeyWindow else { return }
    let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
    if bounds.contains(point) { NSCursor.arrow.set() }
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    guard !isHidden, frame.contains(point) else { return super.hitTest(point) }
    switch mode {
    case .peek: return self
    case .tab where isFading: return tabFace.hitTest(convert(point, from: superview))
    case .tab, .editor: return super.hitTest(point)
    }
  }

  override func mouseDown(with event: NSEvent) {}
  override func rightMouseDown(with event: NSEvent) {}
  override func otherMouseDown(with event: NSEvent) {}
  override func scrollWheel(with event: NSEvent) {}
}
