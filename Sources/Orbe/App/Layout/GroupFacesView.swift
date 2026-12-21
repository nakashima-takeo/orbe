import AppKit
import QuartzCore

/// 連の器: タブ面（Z=0、端末またはハーネス）の上にエディター面（Z=1）を重ねた 2 層。
/// 中身のタブ面ビューとエディター面は常に器いっぱいで、切替・開閉・透かしで端末の PTY リサイズは起きない。
final class GroupFacesView: NSView {
  /// Z=0 層へ同列に格納するタブの面（端末／ハーネス）。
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
  /// タブ面に差している面（連の materialize 済みタブ）。
  private(set) var tabFaces: [TabFace] = []
  /// 見せている 1 枚。
  private(set) var shownFace: TabFace?
  /// 非 flipped（下端原点）を維持し、`y = editorBar` のクリップで子ビューの座標・寸法を変えない。
  private let tabFace = NSView()
  /// エディター面。pane を包む view で、開閉の可視と濃さはここに掛ける。
  private let editorFace = NSView()

  /// 動かす濃さ——エディター面の全体か、上のバーより下か。
  private enum Fade {
    case editorFace
    case belowBar
  }

  /// 見せ方。
  enum Mode {
    case tab
    case editor
    /// 透かし: エディターを開いたまま、上のバーを残してその下を見えなくし、タブを見せる。エディター面は隠さないので first
    /// responder は動かない。
    case peek
  }

  /// 見せ方。器はタブで生まれる。
  private(set) var mode = Mode.tab
  /// エディターを開いているか（見せ方がタブでない）。
  var isEditorOpen: Bool { mode != .tab }
  /// 動きの途中の濃さ（動いていなければ nil）。
  private var fade: Fade?
  /// 切り替わりの動きの途中か。
  var isFading: Bool { fade != nil }
  /// 最後に始めた動きの番号。置き換えられた動きの完了通知は、置き換えた直後に届くので、番号で見分けて捨てる。
  private var fadeGeneration = 0

  /// 動きを減らすか。システムの設定を反映して変化に追従する（テストは直接決める）。真なら切り替わりは即時。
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

  /// 窓の環境（透過・言語・フォント割り当て・サイドバーの状態）をエディター面へ配る。
  func configure(
    translucency: ChromeTranslucency, localization: LocalizationStore,
    fontResolver: ChromeFontResolver, sidebar: EditorSidebarState
  ) {
    editor.configure(
      translucency: translucency, localization: localization, fontResolver: fontResolver,
      sidebar: sidebar)
  }

  // MARK: - タブ面

  /// タブの面をタブ面へ差す（隠したまま）。窓に付く前に器の寸法へ確定させ、端末の初回 PTY 寸法を揃える。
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

  /// タブの面をタブ面から外す（既に別の器へ移っていれば何もしない）。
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

  /// 見せるタブの面を替え、エディター面の直下タブ種別を同期する。frame・見せ方には触れない。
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

  /// 配下の端末へ描画要否を渡す。タブ面の可視（エディターに覆われているか）は関わらない。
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

  /// 配下の端末面・ハーネス面・エディター面のリンクホバープレビューを一括消去する。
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

  /// 器か祖先が隠れた・現れた。窓に付いていない器にも届く。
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

  /// タブ面の見せる範囲——透かしている間はバーの下端から下、それ以外は器いっぱい。
  private func placeTabFace() {
    let bar = mode == .peek || fade == .belowBar ? min(Theme.Layout.editorBar, bounds.height) : 0
    let frame = NSRect(x: 0, y: bar, width: bounds.width, height: bounds.height - bar)
    if tabFace.frame != frame { tabFace.frame = frame }
  }

  // MARK: - 見せ方

  /// 見せ方を反映する。同じ値なら何もしない（進行中の動きを切らない）。端末とエディターの間はエディター面の濃さを `base` で、
  /// エディターと透かしの間はバーより下の濃さを `quick` でフェードし、端末と透かしの間は即時。`animated` でも、器が窓に無い・
  /// 器か祖先が隠れている・動きを減らす設定なら即時。動きの途中で反転したら、今見えている濃さから逆へ続ける。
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

  /// 濃さ `face` を掛ける層。
  private func fadeLayer(_ face: Fade) -> CALayer? {
    switch face {
    case .editorFace: editorFace.layer
    case .belowBar: editor.belowBar.layer
    }
  }

  /// 見せ方と動きの途中の濃さから、両面の可視・2 つの濃さ・端末面の範囲を導き、透かしているかをエディター面へ渡す。エディター
  /// 面を隠すのは見せ方が端末で動きの途中でないときだけ。端末面を隠すのは見せ方がエディターで動きの途中でないときだけ（描画は
  /// 続く）。
  private func applyFaces() {
    editorFace.alphaValue = mode == .tab ? 0 : 1
    editor.belowBar.alphaValue = mode == .peek ? 0 : 1
    editorFace.isHidden = mode == .tab && fade == nil
    tabFace.isHidden = mode == .editor && fade == nil
    editor.isPeeking = mode == .peek
    placeTabFace()
  }

  /// 透かしへ入るとき、ポインタが器の上なら矢印にする。透かしている間、見えないエディターはポインタを持たない（窓の hit-test が
  /// 器を返す）ので、入る前の形が残らないようにする。
  private func showArrowPointer() {
    guard let window, window.isKeyWindow else { return }
    let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
    if bounds.contains(point) { NSCursor.arrow.set() }
  }

  /// クリックの届き先は見せ方に従う。閉じる途中のエディター面はまだ見えているが、クリックは下の端末面へ通す（エディター面が
  /// クリックを受けると、隠れる view に first responder が残る）。透かしている間は器自身が受ける——上のバーも押せず、見えない
  /// エディターのボタンを押さず、端末へフォーカスを移さない。
  override func hitTest(_ point: NSPoint) -> NSView? {
    guard !isHidden, frame.contains(point) else { return super.hitTest(point) }
    switch mode {
    case .peek: return self
    case .tab where isFading: return tabFace.hitTest(convert(point, from: superview))
    case .tab, .editor: return super.hitTest(point)
    }
  }

  // 器がマウスを受けるのは透かしている間だけ。受けた押下とスクロールは何もせずに終える（親の view へ渡さない）。
  override func mouseDown(with event: NSEvent) {}
  override func rightMouseDown(with event: NSEvent) {}
  override func otherMouseDown(with event: NSEvent) {}
  override func scrollWheel(with event: NSEvent) {}
}
