import AppKit
import OrbeEditorCore
import QuartzCore
import simd

/// 置き場（main 側）——面の並び（→ `MetalSurfaceStack`）が持ち、並びの区画の列を上から積んで描く先。view・描画先と刻み・
/// スクロールの箱・出す 1 か所を 1 つずつ持ち、載っている面を 1 コマに描く。面は大きさ・倍率・色空間・外観・見えているか・
/// 焦点・位置と範囲を、載っている置き場から受ける。view・Metal の層・表示の刻みは、view が初めて要るときに作る。
@MainActor
final class SurfacePlace {
  /// 主を持つもの——キーの行き先の面か、面の並びが描く絵の文か。
  enum Primary {
    case keySurface
    case stackText
  }

  let id: Int
  let scroll: ScrollBox
  /// 置き場を持つ面の並びと、置き場の箱。
  unowned let stack: MetalSurfaceStack
  let box = PlaceBox()
  private var loadedView: MetalTextView?
  /// 面自身の入力の処理の入れ子の深さ（→ `inputScope`）。
  var inputDepth = 0
  /// ポインタの処理の入れ子の深さ（→ `pointerScope`）と、出す 1 か所でポインタを引き直す印。
  var pointerDepth = 0
  var pointerDirty = false
  /// 位置が変わった後の道を最後に通したときの鍵と、最後にポインタを引き直した位置と区画の上端（→ `syncAfterPositionChange`）。
  var synced: PositionKey?
  var pointerSynced: PointerKey?
  /// 最後にポインタを引いたとき、ポインタの下で当たりの変わりうるものかホバーの状態を持っていた（→ `refreshPointerIfDirty`）。
  var pointerTargetsHeld = false
  /// main がスクロールの箱の物理を動かした回数——出来事を当てた・送りを止めた（→ `StackShown.Stamp`）。
  private(set) var scrollRevision = 0
  /// 一番外側の入力の処理でスクロールの出来事を当てた後に求めた見せ方（処理の終わりの出す 1 回が引き継ぐ。→ `flush`）。
  var pendingInputShown: StackShown?
  /// view が窓の key で first responder（キーの行き先の面に焦点がある）。
  private(set) var isFocused = false
  /// 主を持つもの。キー・IME・コマンドのセレクタ・メニューの有効判定・コピーと、キーの行き先の
  /// 面に焦点があるかの描き方は、これで決まる。
  private(set) var primary = Primary.keySurface
  /// 動きを減らす設定（「視差効果を減らす」）。なめらかな送りを一瞬に落とすかと、帯とつまみのフェードに使われる。
  var reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
    didSet {
      guard reduceMotion != oldValue else { return }
      stack.invalidate()
    }
  }
  private var hasDisplayLink = false

  /// 面の並び `stack` の置き場。
  init(stack: MetalSurfaceStack) {
    id = RenderIDs.next()
    scroll = ScrollBox()
    self.stack = stack
    let box = box
    let id = id
    let scroll = scroll
    let notify: @Sendable () -> Void = { [weak self] in
      DispatchQueue.main.async {
        MainActor.assumeIsolated { self?.scrollDidAdvance() }
      }
    }
    RenderThread.shared.perform { renderer in
      renderer.attachPlace(id: id, scroll: scroll, box: box, notify: notify)
    }
  }

  isolated deinit {
    let id = id
    RenderThread.shared.perform { $0.detachPlace(id) }
  }

  /// 載っている面。
  var surfaces: [MetalTextSurface] { stack.mounted }

  /// キーと IME の行き先の面（並びが持つ。行き先が無ければ nil）。
  var keySurface: MetalTextSurface? { stack.keySurfaceIfMounted }

  /// 主を持つ面——キーと IME とコマンドが効く面（並びの絵の文が主を持つ間は nil）。
  var primarySurface: MetalTextSurface? {
    primary == .keySurface ? keySurface : nil
  }

  /// 面の並びが描く絵の文が主を持つ（並びが、絵の選べる文の上の押下で呼ぶ）——キーの行き先の面の変換を確定し、⌘D の続きを
  /// 終え、その面の絵の差し込みの文の選択を解き、その面を焦点の無い姿で描かせ、AppKit に入力の文脈を取り直させる。
  func stackTextDidTakePrimary() {
    guard primary != .stackText else { return }
    if let key = keySurface {
      key.primarySite?.editor.finishComposition(.commit)
      key.primarySite?.editor.focusDidLeave()
      if key.primary == .zoneText { key.setPrimary(.body) }
      key.updateFocus(false)
    }
    primary = .stackText
    viewIfLoaded?.clearCommandHoveredLink()
    syncInputContext()
  }

  /// 主をキーの行き先の面へ戻す——面が主を名乗った（→ `MetalTextSurface.setPrimary`）・キーの行き先の面が替わった・Esc・
  /// 選んだまとまりが消えた。並びの絵の文の選択を解き、キーの行き先の面を今の焦点で描かせ、AppKit に入力の文脈を取り直させる。
  func returnPrimaryToKeySurface() {
    guard primary == .stackText else { return }
    primary = .keySurface
    stack.clearTextSelection()
    keySurface?.updateFocus(isFocused)
    syncInputContext()
  }

  /// AppKit に入力の文脈を取り直させる——first responder の `inputContext` と食い違えば、AppKit が前の文脈を
  /// deactivate・新しい文脈を activate する（activate・deactivate はシステムが呼ぶ口なので直に呼ばない）。
  func syncInputContext() {
    if isFirstResponder { _ = NSTextInputContext.current }
  }

  /// 点（view の座標）の下の区画の面。
  func surface(at point: CGPoint) -> MetalTextSurface? { stack.surface(at: point) }

  /// 面 `surface` の描く矩形の左上（view の座標。左右の面の区画の右の面は、境の線の右）。
  func origin(of surface: MetalTextSurface) -> CGPoint {
    CGPoint(x: stack.frame(of: surface).x, y: 0)
  }

  /// 面 `surface` の点の下の行き先 `target` を押した。本文・入力欄・絵の差し込みの選べる文と、ほかに当たらない所を押せば、
  /// その面がキーの行き先になる。
  func press(_ surface: MetalTextSurface, _ target: SurfaceTarget) {
    switch target {
    case .body, .field, .zoneText, .zoneSpace: stack.makeKey(surface)
    case .button, .leadingMark, .foldBand, .rowBand, .gutterButton, .gutterSpace, .numberSelect:
      break
    }
  }

  // MARK: - view

  /// 置き場の view（初めて要るときに作る）。
  var view: MetalTextView {
    if let loadedView { return loadedView }
    let view = MetalTextView()
    loadedView = view
    view.place = self
    return view
  }

  /// 作ってあれば view。
  var viewIfLoaded: MetalTextView? { loadedView }

  /// view が first responder。
  var isFirstResponder: Bool {
    guard let loadedView else { return false }
    return loadedView.window?.firstResponder === loadedView
  }

  /// 色を解く外観（view が無ければアプリの外観）。
  var appearance: NSAppearance { loadedView?.effectiveAppearance ?? Self.applicationAppearance }

  /// アプリの外観。
  static var applicationAppearance: NSAppearance {
    NSApp?.effectiveAppearance ?? NSAppearance(named: .aqua)!
  }

  /// view の大きさ・倍率・描く色空間・見えているかが変わった。
  func viewStateDidChange(size: CGSize, scale: CGFloat, space: CGColorSpace, visible: Bool) {
    stack.viewStateDidChange(size: size, scale: scale, space: space, visible: visible)
  }

  /// 焦点（first responder で、窓が key）が変わりうる。並びでは、主を持つキーの行き先の面だけが焦点のある姿になる。
  func updateFocus(_ focused: Bool) {
    isFocused = focused
    let holder = primarySurface
    for surface in stack.mounted { surface.updateFocus(focused && surface === holder) }
    stack.textSelectionFocusDidChange()
    if !focused { viewIfLoaded?.clearCommandHoveredLink() }
  }

  func appearanceDidChange() {
    for surface in surfaces { surface.appearanceDidChange() }
    stack.appearanceDidChange()
  }

  func setCaretBlinks(_ blinks: Bool) {
    for surface in surfaces { surface.setCaretBlinks(blinks) }
  }

  /// view が窓に載った。view の display link を描画スレッドの run loop に載せる（初めて載ったときだけ）。
  func attachDisplayLink() {
    guard !hasDisplayLink, let view = loadedView, let layer = view.metalLayer else { return }
    hasDisplayLink = true
    let link = Transfer(
      value: view.displayLink(
        target: DisplayLinkTarget(id: id), selector: #selector(DisplayLinkTarget.step(_:))))
    let target = LayerTarget(layer: layer)
    let id = id
    RenderThread.shared.perform { renderer in
      renderer.bind(id, target: target, clock: DisplayLinkClock(link: link.value))
    }
  }

  /// 俯瞰を描く面——文書の形の並びに載っている面（無ければ nil）。
  var overviewSurface: MetalTextSurface? {
    stack.overview == .document ? stack.mounted.first : nil
  }

  // MARK: - スクロール

  /// 面 `surface` から見た今の位置と範囲——まだ出していないずらし・範囲・位置（`applyingPendingPlace` が真のとき。取引の
  /// 中で置いた位置を含む）を当てた値。
  func scrollState(
    of surface: MetalTextSurface, at t: Double, applyingPendingPlace: Bool = true
  ) -> (
    position: SIMD2<Double>, limits: ScrollPhysics.Limits
  ) {
    stack.scrollState(of: surface, at: t, applyingPendingPlace: applyingPendingPlace)
  }

  /// 指のスクロールの始まりと終わりを IME にも知らせる（候補窓・音声入力の印をスクロールの間は隠し、終わりで置き直す）。
  func scrollWheel(_ event: NSEvent) {
    let context = loadedView?.inputContext
    if event.phase == .began { context?.textInputClientWillStartScrollingOrZooming() }
    scroll(ScrollInput(event))
    if event.phase == .ended || event.phase == .cancelled {
      context?.invalidateCharacterCoordinates()
      context?.textInputClientDidEndScrollingOrZooming()
    }
  }

  /// スクロールの出来事（面自身の入力）をその場で箱の物理へ当てて描画スレッドを起こし、位置が変わった後の道をその場で
  /// 通し、それへの反応は処理の終わりで出す。当てた位置は当てた時点で描画スレッドから見えるので、起こすのを処理の終わりまで
  /// 待たない（待つと、main が詰まった後にまとめて届いた出来事の分だけ、起こされたコマが組む行が増える）。先に置いて
  /// まだ出していない位置と範囲があれば、出来事より前のことなので先に出す。一番外側の処理なら、位置が変わった後の道で
  /// 求めた見せ方を、処理の終わりの出す 1 回へ引き継ぐ。
  func scroll(_ input: ScrollInput) {
    inputScope {
      if stack.pendingPosition != nil || stack.pendingScrollDeltaY != 0 || stack.isDirty
        || surfaces.contains(where: { $0.pending.limits != nil })
      {
        flush()
      }
      guard scroll.apply(input) else { return }
      scrollRevision += 1
      stack.glideTarget = nil
      wake()
      let shown = syncAfterPositionChange()
      if inputDepth == 1 { pendingInputShown = shown }
      stack.notifyGlideEndedIfNeeded()
    }
  }

  /// 目的地へ送っている途中なら、時刻 `t` の位置で止める（→ `ScrollBox.stopGlide`）。止めたら true。
  func stopGlide(at t: Double) -> Bool {
    guard scroll.stopGlide(at: t) else { return false }
    scrollRevision += 1
    return true
  }

  /// 送り方 `motion` の動きを解く（一瞬か「視差効果を減らす」の間は nil）。
  func resolveGlide(_ motion: ScrollMotion) -> ScrollGlide? {
    reduceMotion ? nil : motion.glide
  }

  /// 描画スレッドだけが変える位置と範囲（端への戻り・目的地への送り・組んだ行で伸びた横の範囲・入力欄の横の送り）が
  /// 変わった。着地済みの目的地を捨て、位置が変わった後の道を通し、送りが終わっていれば知らせ、入力欄で変換していれば
  /// 候補窓を追従させる。それへの反応は処理の終わりで出す。一番外側の処理なら、位置が変わった後の道で求めた見せ方を、
  /// 処理の終わりの出す 1 回へ引き継ぐ。
  func scrollDidAdvance() {
    inputScope {
      let now = CACurrentMediaTime()
      stack.pruneGlideTarget(at: now)
      let shown = syncAfterPositionChange()
      if inputDepth == 1 { pendingInputShown = shown }
      stack.notifyGlideEndedIfNeeded(at: now)
      for surface in surfaces {
        if let site = surface.primarySite, !site.isBody, site.editor.isComposing {
          site.inputMethodCoordinatesDidChange()
        }
      }
    }
  }

  // MARK: - 撮影

  /// 今の位置の 1 コマを画面外に描いた絵（撮影）。出す前の状態をその場で出し、描画スレッドの仕事の完了を待つ。
  func snapshot() -> CGImage? {
    flush()
    let id = id
    return RenderThread.shared.performAndWait {
      Transfer(value: $0.snapshot(id, at: CACurrentMediaTime()))
    }.value
  }
}

/// 描画スレッドで面と置き場を引く通し番号（面と置き場で 1 つの列）。
@MainActor
enum RenderIDs {
  private static var last = 0

  static func next() -> Int {
    last += 1
    return last
  }
}
