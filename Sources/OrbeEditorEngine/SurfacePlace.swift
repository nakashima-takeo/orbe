import AppKit
import OrbeEditorCore
import QuartzCore
import simd

/// 置き場（main 側）——面が載って描かれる先。view・描画先と刻み・スクロールの箱・出す 1 か所を 1 つずつ持ち、載っている面を
/// 1 コマに描く。面は大きさ・倍率・色空間・外観・見えているか・焦点・位置と範囲を、載っている置き場から受ける。
///
/// 載せるものの決め方は 2 通り——面 1 枚を view の全体に載せる（面自身の置き場。面は作られたときに持つ）か、面の並びの
/// 区画の列を上から積む（→ `MetalSurfaceStack`）。view・Metal の層・表示の刻みは、view が初めて要るときに作る。
@MainActor
final class SurfacePlace {
  /// 主を持つもの——キーの行き先の面か、面の並びが描く絵の文か。
  enum Primary {
    case keySurface
    case stackText
  }

  let id: Int
  let scroll: ScrollBox
  /// 全体に載っている面（面自身の置き場は面が持つので、面を弱く持つ）。
  private(set) weak var surface: MetalTextSurface?
  /// 面の並び（面の並びの置き場は並びが持つ）と、置き場の箱。
  private(set) weak var stack: MetalSurfaceStack?
  let box: PlaceBox?
  private var loadedView: MetalTextView?
  /// 面自身の入力の処理の入れ子の深さ（→ `inputScope`）。
  var inputDepth = 0
  /// view が窓の key で first responder（キーの行き先の面に焦点がある）。
  private(set) var isFocused = false
  /// 主を持つもの（面自身の置き場では、いつも面）。キー・IME・コマンドのセレクタ・メニューの有効判定・コピーと、キーの行き先の
  /// 面に焦点があるかの描き方は、これで決まる。
  private(set) var primary = Primary.keySurface
  private var hasDisplayLink = false

  /// 面 `surface` 自身の置き場。
  convenience init(surface: MetalTextSurface) {
    self.init(surface: surface, stack: nil)
  }

  /// 面の並び `stack` の置き場。
  convenience init(stack: MetalSurfaceStack) {
    self.init(surface: nil, stack: stack)
  }

  private init(surface: MetalTextSurface?, stack: MetalSurfaceStack?) {
    id = RenderIDs.next()
    scroll = ScrollBox()
    self.surface = surface
    self.stack = stack
    let box = stack.map { _ in PlaceBox() }
    self.box = box
    let id = id
    let scroll = scroll
    let notify: @Sendable () -> Void = { [weak self] in
      DispatchQueue.main.async {
        MainActor.assumeIsolated { self?.scrollDidAdvance() }
      }
    }
    let surfaceID = surface?.id
    RenderThread.shared.perform { renderer in
      renderer.attachPlace(id: id, scroll: scroll, stack: box, notify: notify)
      if let surfaceID { renderer.mount(surfaceID, on: id) }
    }
  }

  isolated deinit {
    let id = id
    RenderThread.shared.perform { $0.detachPlace(id) }
  }

  /// 載っている面。
  var surfaces: [MetalTextSurface] { stack?.mounted ?? surface.map { [$0] } ?? [] }

  /// キーと IME の行き先の面（面の並びでは並びが持つ。行き先が無ければ nil）。
  var keySurface: MetalTextSurface? {
    if let stack { return stack.keySurfaceIfMounted }
    return surface
  }

  /// 主を持つ面——キーと IME とコマンドが効く面（並びの絵の文が主を持つ間は nil）。
  var primarySurface: MetalTextSurface? {
    primary == .keySurface ? keySurface : nil
  }

  /// 面の並びが描く絵の文が主を持つ（並びが、絵の選べる文の上の押下で呼ぶ）——キーの行き先の面の変換を確定し、その面の
  /// 絵の差し込みの文の選択を解き、その面を焦点の無い姿で描かせる。
  func stackTextDidTakePrimary() {
    guard stack != nil, primary != .stackText else { return }
    if let key = keySurface {
      key.primarySite?.editor.finishComposition(.commit)
      if key.primary == .zoneText { key.setPrimary(.body) }
      key.updateFocus(false)
    }
    primary = .stackText
  }

  /// 主をキーの行き先の面へ戻す——面が主を名乗った（→ `MetalTextSurface.setPrimary`）・キーの行き先の面が替わった・Esc・
  /// 選んだまとまりが消えた。並びの絵の文の選択を解き、キーの行き先の面を今の焦点で描かせる。
  func returnPrimaryToKeySurface() {
    guard primary == .stackText else { return }
    primary = .keySurface
    stack?.clearTextSelection()
    keySurface?.updateFocus(isFocused)
  }

  /// 点（view の座標）の下の面——全体に載っている面か、並びの点の下の区画の面。
  func surface(at point: CGPoint) -> MetalTextSurface? {
    if let stack { return stack.surface(at: point) }
    return surface
  }

  /// 面 `surface` の描く矩形の左上（view の座標。面の並びの左右の面の区画の右の面は、境の線の右）。
  func origin(of surface: MetalTextSurface) -> CGPoint {
    guard let stack else { return .zero }
    return CGPoint(x: stack.frame(of: surface).x, y: 0)
  }

  /// 面 `surface` の点の下の行き先 `target` を押した。面の並びでは、本文・入力欄・絵の差し込みの選べる文とほかに当たらない
  /// 所を押せば、その面がキーの行き先になる。
  func press(_ surface: MetalTextSurface, _ target: SurfaceTarget) {
    guard let stack else { return }
    switch target {
    case .body, .field, .zoneText, .zoneSpace: stack.makeKey(surface)
    case .button, .leadingMark, .foldBand: break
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
  var appearance: NSAppearance {
    loadedView?.effectiveAppearance ?? NSApp?.effectiveAppearance ?? NSAppearance(named: .aqua)!
  }

  /// view の大きさ・倍率・描く色空間・見えているかが変わった。
  func viewStateDidChange(size: CGSize, scale: CGFloat, space: CGColorSpace, visible: Bool) {
    surface?.viewStateDidChange(size: size, scale: scale, space: space, visible: visible)
    stack?.viewStateDidChange(size: size, scale: scale, space: space, visible: visible)
  }

  /// 焦点（first responder で、窓が key）が変わりうる。並びでは、主を持つキーの行き先の面だけが焦点のある姿になる。
  func updateFocus(_ focused: Bool) {
    isFocused = focused
    surface?.updateFocus(focused)
    if let stack {
      let holder = primarySurface
      for surface in stack.mounted { surface.updateFocus(focused && surface === holder) }
      stack.textSelectionFocusDidChange()
    }
  }

  func appearanceDidChange() {
    for surface in surfaces { surface.appearanceDidChange() }
    stack?.appearanceDidChange()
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

  /// 俯瞰の上の区画（面が俯瞰を描いていなければ nil）。
  func overviewArea(at point: CGPoint) -> OverviewPointer.Area? {
    surface?.overviewArea(at: point)
  }

  // MARK: - スクロール

  /// 面 `surface` から見た今の位置と範囲——まだ出していないずらし・範囲・位置（取引の中で置いた位置を含む）を当てた値。
  func scrollState(of surface: MetalTextSurface, at t: Double) -> (
    position: SIMD2<Double>, limits: ScrollPhysics.Limits
  ) {
    if let stack { return stack.scrollState(of: surface, at: t) }
    return scroll.peek(
      at: t, shift: surface.pending.shift, limits: surface.pending.limits,
      place: surface.transaction?.scrollTo ?? surface.pending.position)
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

  /// スクロールの出来事（面自身の入力）をその場で箱の物理へ当てて描画スレッドを起こし、見えている範囲をその場で知らせ、
  /// それへの反応は処理の終わりで出す。当てた位置は当てた時点で描画スレッドから見えるので、起こすのを処理の終わりまで
  /// 待たない（待つと、main が詰まった後にまとめて届いた出来事の分だけ、起こされたコマが組む行が増える）。先に置いて
  /// まだ出していない位置と範囲があれば、出来事より前のことなので先に出す。
  func scroll(_ input: ScrollInput) {
    inputScope {
      if stack?.pendingPosition != nil || stack?.isDirty == true
        || surfaces.contains(where: { $0.pending.position != nil || $0.pending.limits != nil })
      {
        flush()
      }
      guard scroll.apply(input) else { return }
      stack?.glideTarget = nil
      wake()
      for surface in surfaces { surface.refreshViewport() }
      stack?.refreshSections()
    }
  }

  /// 描画スレッドだけが変える位置と範囲（端への戻り・組んだ行で伸びた横の範囲・入力欄の横の送り）が変わった。入力欄で
  /// 変換していれば、候補窓を新しい送りに付いてこさせる。
  func scrollDidAdvance() {
    for surface in surfaces { surface.refreshViewport() }
    stack?.refreshSections()
    for surface in surfaces {
      if let site = surface.primarySite, !site.isBody, site.editor.isComposing {
        site.inputMethodCoordinatesDidChange()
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
