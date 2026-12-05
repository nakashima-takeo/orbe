import AppKit
import QuartzCore

/// 置き場の view。`CAMetalLayer` を裏打ちの層に持つ layer-backed の view で、描き直しの方針は `.never`——画面には層の
/// 中身（描画スレッドが出した drawable）だけが出て、AppKit はライブリサイズ中も含めて `draw(_:)` を呼ばない。
/// `cacheDisplay`（gallery・flow の撮影）では `draw(_:)` が呼ばれるので、描画スレッドが同じ 1 コマを画面外に描いた絵を
/// 描く——AppKit の view と同じ撮り方で面を撮れる。
///
/// 置き場の唯一の受け口（first responder）。出来事の入口はどれも、まず載っている面を決め、次に行き先を決める 1 段
/// （→ `SurfaceTarget`）を通る——
/// 点を持つ入口（押す・右クリック・落とす・字の位置・ポインタの形）は点の下の行き先へ（字の位置は主の場の上だけ）、
/// 点を持たない入口（キー・IME・コマンドのセレクタ・メニューの有効判定・undo の入れ物・サービス）は主の場へ。キーは
/// `interpretKeyEvents` で IME と macOS のキー割り当て（利用者の DefaultKeyBinding を含む）に通し、IME の呼び出しは
/// 場の編集係の IME の入口へ
/// （→ `MetalTextView+Input`）、届いた標準のセレクタは編集のコマンドへ写す（→ `MetalTextView+Commands`）。マウスは
/// `MouseSelection` が持ち、変換中はまず IME へ渡す。クリップボード・サービス・右クリックは `MetalTextView+Pasteboard`、
/// ドラッグ＆ドロップは `MetalTextView+Drag`、ポインタの形とホバーは `MetalTextView+Pointer`。
final class MetalTextView: TextSurfaceInputView {
  weak var place: SurfacePlace? {
    didSet {
      pointer.surface = surface
      overview.surface = surface
    }
  }
  /// 点を持たない出来事を受ける面（主を持つキーの行き先の面。並びの絵の文が主を持つ間は nil）。点を持つ出来事は点の下の面が
  /// 受ける（→ `SurfacePlace.surface(at:)`）。
  var surface: MetalTextSurface? { place?.primarySurface }
  /// 落とす位置の印を出している面。
  weak var dropSurface: MetalTextSurface?
  private var observers: [NSObjectProtocol] = []
  let pointer = MouseSelection()
  /// 俯瞰の押下・ドラッグ・ホバー。
  let overview = OverviewPointer()
  /// 本文の場の入力の仕組みとの窓口。テストは偽の IME に差し替える。
  var textInputContext: NSTextInputContext? {
    get { place?.keySurface?.bodySite.inputContext }
    set { place?.keySurface?.bodySite.inputContext = newValue }
  }
  /// 写す・貼るペーストボード（既定は一般）。テストは名前つきの専用のものに差し替える。
  var pasteboard = NSPasteboard.general
  /// この view から始めた本文のドラッグの元の面と、運んでいる範囲（ドラッグの間だけ）。
  var draggedText: (surface: MetalTextSurface, range: NSRange)?
  /// ドラッグ中の自動スクロールの前の刻みの時刻。
  var dropScrollTime: CFTimeInterval?
  /// 置いた落とす位置の印。
  var shownDrop: Int?
  /// サービスに平文を送り・受けられると、アプリで 1 回だけ届け出た。
  @MainActor private static var registeredServices = false

  init() {
    super.init(frame: .zero)
    wantsLayer = true
    layerContentsRedrawPolicy = .never
    // 大きさが変わった直後のコマは伸ばさず左上寄せで出し（AppKit が反転を考えて層の contentsGravity へ写す）、縮んだ
    // ときの古い大きな drawable を面の外（隣のペイン）へはみ出させない。
    layerContentsPlacement = .topLeft
    clipsToBounds = true
    let focuslessHits = FocuslessHitView()
    focuslessHits.autoresizingMask = [.width, .height]
    addSubview(focuslessHits)
    registerForDraggedTypes([.string, .fileURL])
    if !Self.registeredServices {
      Self.registeredServices = true
      NSApp?.registerServicesMenuSendTypes([.string], returnTypes: [.string])
    }
  }

  required init?(coder: NSCoder) { fatalError("not supported") }

  override func makeBackingLayer() -> CALayer {
    let layer = CAMetalLayer()
    layer.device = RenderThread.device
    // 字の縁は Core Graphics と同じく色空間の値のまま（線形にせず）合成するので、_srgb の形式にしない。
    layer.pixelFormat = .bgra8Unorm
    layer.framebufferOnly = true
    layer.isOpaque = false
    // 描いてから画面に出るまでを短くする（drawable 2 枚）。
    layer.maximumDrawableCount = 2
    layer.needsDisplayOnBoundsChange = false
    return layer
  }

  var metalLayer: CAMetalLayer? { layer as? CAMetalLayer }

  override var isFlipped: Bool { true }
  override var isOpaque: Bool { false }
  override var acceptsFirstResponder: Bool { true }
  /// 主の場の入力の文脈（主が編集の場でないか、読むだけの場なら nil——キーはキー割り当てだけを通り、IME は変換を始めない）。
  override var inputContext: NSTextInputContext? {
    guard let site = surface?.primarySite, site.isEditable else { return nil }
    return site.inputContext
  }
  override var composing: Bool { surface?.primarySite?.editor.isComposing ?? false }

  /// VS Code の複数カーソルのキー（macOS の標準のキー割り当てに無いもの）→ セレクタ。キーは修飾（⌘⇧⌥⌃）と、矢印か
  /// 修飾を除いた字で引く。
  static let multiCursorKeys: [KeyChord: Selector] = [
    KeyChord("d", [.command]): #selector(addSelectionToNextFindMatch(_:)),
    KeyChord("l", [.command, .shift]): #selector(selectHighlights(_:)),
    KeyChord("u", [.command]): #selector(cursorUndo(_:)),
    KeyChord(.upArrow, [.command, .option]): #selector(insertCursorAbove(_:)),
    KeyChord(.downArrow, [.command, .option]): #selector(insertCursorBelow(_:)),
  ]

  /// 複数カーソルのキーと入力欄の ⌘↵ は key equivalent の段で引く——view の階層を回るこの段はメインメニュー（サービスを
  /// 含む）より先なので、選択を渡せるサービスの受け手でも、同じキーのサービス（⌘⇧L の「Google で検索」など）に先を
  /// 越されない。焦点が自分にあるときだけ引くので、端末に焦点があるときのキーには当たらない。変換中は窓の根が先に IME へ
  /// 渡し、IME が使わなかったキーだけがここへ来る（コマンドも ⌘↵ も変換を確定してから動く。押し続けた ⌘↵ の繰り返しは
  /// 食って何もしない——「送る」は押した瞬間に 1 回だけ）。
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
    let chord = KeyChord(event)
    if Self.submitKeys.contains(chord), let surface, let site = surface.primarySite,
      let field = site.field
    {
      surface.userDidInput()
      guard !event.isARepeat else { return true }
      surface.input(keystroke: event.timestamp) {
        site.editor.finishComposition(.commit)
        field.didSubmit?(field)
      }
      return true
    }
    guard let selector = Self.multiCursorKeys[chord] else {
      return super.performKeyEquivalent(with: event)
    }
    surface?.userDidInput()
    surface?.input(keystroke: event.timestamp) { _ = perform(selector, with: nil) }
    return true
  }

  /// 入力欄の「送る」のキー（⌘↵。テンキーの Enter も）。
  static let submitKeys: Set<KeyChord> = [
    KeyChord("\r", [.command]), KeyChord("\u{3}", [.command]),
  ]

  /// IME が ⌘ キーの間に確定と次の未確定を続けて返しても、描くのは 1 状態だけ。
  override func offerKeyEquivalentToInputMethod(_ event: NSEvent) -> Bool {
    guard composing, let surface else { return false }
    var used = false
    surface.input { used = super.offerKeyEquivalentToInputMethod(event) }
    return used
  }

  // MARK: - 大きさ・倍率・見えているか

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    stateDidChange()
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    stateDidChange()
  }

  /// 窓の覆われ方（見えているか）と key の出入り（焦点）、システムの色の変化（アクセント色が選択の色を変える）、点滅しない
  /// 挿入ポイントの設定を見る。押して
  /// いる間に窓から外れると mouse-up は届かない（文書の切り替えが面を外す）ので、ここでマウスの操作を終える。
  override func viewWillMove(toWindow newWindow: NSWindow?) {
    super.viewWillMove(toWindow: newWindow)
    for observer in observers { NotificationCenter.default.removeObserver(observer) }
    observers = []
    guard let newWindow else {
      pointer.cancel()
      place?.inputScope {
        overview.cancel()
        place?.stack?.cancelPress()
      }
      surface?.primarySite?.editor.finishComposition(.commit)
      return
    }
    let names: [Notification.Name] = [
      NSWindow.didChangeOcclusionStateNotification, NSWindow.didBecomeKeyNotification,
      NSWindow.didResignKeyNotification,
    ]
    let changed: @Sendable (Notification) -> Void = { [weak self] _ in
      MainActor.assumeIsolated {
        self?.stateDidChange()
        self?.focusStateDidChange()
      }
    }
    observers = names.map {
      NotificationCenter.default.addObserver(
        forName: $0, object: newWindow, queue: nil, using: changed)
    }
    observers.append(
      NotificationCenter.default.addObserver(
        forName: NSColor.systemColorsDidChangeNotification, object: nil, queue: nil
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.place?.appearanceDidChange() }
      })
    observers.append(
      NSWorkspace.shared.notificationCenter.addObserver(
        forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil,
        queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.reduceMotionDidChange() }
      })
    observers.append(
      NotificationCenter.default.addObserver(
        forName: CaretBlinking.didChangeNotification, object: nil, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.place?.setCaretBlinks(CaretBlinking.systemPreference) }
      })
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil { place?.attachDisplayLink() }
    reduceMotionDidChange()
    stateDidChange()
    focusStateDidChange()
  }

  /// 焦点（first responder で、窓が key）を置き場へ写す。
  func focusStateDidChange() {
    guard let window else {
      place?.updateFocus(false)
      return
    }
    place?.updateFocus(window.firstResponder === self && window.isKeyWindow)
  }

  override func viewDidHide() {
    super.viewDidHide()
    stateDidChange()
  }

  override func viewDidUnhide() {
    super.viewDidUnhide()
    stateDidChange()
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    place?.appearanceDidChange()
  }

  /// 大きさ・倍率・描く色空間・見えているかを drawable と置き場へ写す。
  ///
  /// 描く色空間は窓の色空間（既定は窓が載る画面の色空間）にする。AppKit は窓の view をこの色空間で描くので、同じ色空間で
  /// 色を解き、字の縁を合成し、絵文字を描けば、画面で AppKit の描く字と同じに見える（別の色空間で描いて層の色合わせに
  /// 任せると、透ける字の縁と絵文字の色がずれる）。窓が別の色空間の画面へ移れば `viewDidChangeBackingProperties` で描き直す。
  func stateDidChange() {
    let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
    let space =
      window?.colorSpace?.cgColorSpace.flatMap { $0.model == .rgb ? $0 : nil }
      ?? FrameMaterial.defaultSpace
    if let metalLayer {
      metalLayer.contentsScale = scale
      metalLayer.colorspace = space
      metalLayer.drawableSize = CGSize(
        width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
    }
    let visible =
      window.map { !isHiddenOrHasHiddenAncestor && $0.occlusionState.contains(.visible) } ?? false
    place?.viewStateDidChange(size: bounds.size, scale: scale, space: space, visible: visible)
  }

  // MARK: - 撮影

  override func draw(_ dirtyRect: NSRect) {
    guard let image = place?.snapshot() else { return }
    NSImage(cgImage: image, size: bounds.size).draw(
      in: bounds, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
      hints: nil)
  }

  // MARK: - 出来事

  override func scrollWheel(with event: NSEvent) {
    surface?.userDidInput()
    place?.stack?.userDidInput()
    place?.scrollWheel(event)
  }

  /// 変換中はまず IME へ渡す（IME が使わなければ、クリックの入口が変換を確定する）。面の並びの上の押下は、どこを押しても
  /// 並びの受け手へ利用者の操作として知らせる。俯瞰の上の押下は俯瞰が受ける
  /// （テキストの選択・ドラッグ＆ドロップは始まらない）。面の並びの見出し・絵だけの区画・境・つまみの上の押下は並びが受け、
  /// 離すまでの出来事も並びが受ける。区画の中身の面へは、面の座標の点で渡す。焦点を取らない所（→ `takesNoFocus(at:)`）の
  /// 押下は、窓からは焦点を取らない子 `FocuslessHitView` を経て届く。
  override func mouseDown(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    if composing, inputContext?.handleEvent(event) == true { return }
    if let place, let stack = place.stack {
      stack.userDidInput()
      var used = false
      place.inputScope { used = stack.mouseDown(event, at: point) }
      if used { return }
    }
    guard let surface = place?.surface(at: point) else { return }
    surface.userDidInput()
    surface.input {
      if overview.mouseDown(at: point) { return }
      let target = surface.target(at: surface.local(point))
      place?.press(surface, target)
      pointer.surface = surface
      pointer.mouseDown(event, in: self, target: target)
    }
  }

  override func mouseDragged(with event: NSEvent) {
    if composing, inputContext?.handleEvent(event) == true { return }
    let point = convert(event.locationInWindow, from: nil)
    if let place, let stack = place.stack, stack.press != nil {
      place.inputScope { _ = stack.mouseDragged(to: point) }
      return
    }
    pointer.surface?.input {
      if overview.mouseDragged(to: point) { return }
      pointer.mouseDragged(event, in: self)
    }
  }

  override func mouseUp(with event: NSEvent) {
    if composing, inputContext?.handleEvent(event) == true { return }
    let point = convert(event.locationInWindow, from: nil)
    if let place, let stack = place.stack, stack.press != nil {
      place.inputScope { _ = stack.mouseUp(at: point) }
      return
    }
    pointer.surface?.input {
      if overview.mouseUp(at: point) { return }
      pointer.mouseUp(event, in: self)
    }
  }

  /// 動きを減らす設定を俯瞰へ写す。
  private func reduceMotionDidChange() {
    let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    place?.inputScope { overview.setReduceMotion(reduce) }
  }

  /// 打鍵を IME と macOS のキー割り当てに通す。1 打鍵を 1 つの取引にし、処理の終わりで出す——セレクタが 2 つ届く打鍵（⌥↓・⌃O・利用者の
  /// DefaultKeyBinding の連続セレクタ）も、IME が「確定 → 次の未確定」を続けて呼ぶ打鍵も、呼び出しごとの状態はその場で
  /// 更新し、描くのは打鍵の後の 1 状態だけ。打鍵の時刻は取引が材料へ添える（打鍵→画面の遅れ）。
  override func keyDown(with event: NSEvent) {
    place?.stack?.userDidInput()
    guard let surface else {
      // 面の並びでキーの行き先が無い間も、スクロールだけのキーは並びが受ける。
      place?.inputScope { interpretKeyEvents([event]) }
      return
    }
    surface.userDidInput()
    surface.input(keystroke: event.timestamp) { interpretKeyEvents([event]) }
  }

  override func becomeFirstResponder() -> Bool {
    let result = super.becomeFirstResponder()
    if result {
      place?.keySurface?.focusDidChange(true)
      focusStateDidChange()
    }
    return result
  }

  /// 焦点を失う前に変換を確定する（窓が key でなくなるだけなら変換は続く）。焦点を失えば ⌘D の続きも終わる。
  override func resignFirstResponder() -> Bool {
    surface?.primarySite?.editor.finishComposition(.commit)
    let result = super.resignFirstResponder()
    if result {
      surface?.inputScope { surface?.primarySite?.editor.focusDidLeave() }
      place?.keySurface?.focusDidChange(false)
      place?.updateFocus(false)
    }
    return result
  }
}

/// キーの組——修飾（⌘⇧⌥⌃）と、矢印か修飾を除いた字（小文字）。矢印に付く function・numericPad の印は見ない。
struct KeyChord: Hashable {
  private let key: String
  private let modifiers: NSEvent.ModifierFlags.RawValue

  private static let relevant: NSEvent.ModifierFlags = [.command, .shift, .option, .control]

  init(_ character: String, _ modifiers: NSEvent.ModifierFlags) {
    key = character
    self.modifiers = modifiers.intersection(Self.relevant).rawValue
  }

  init(_ special: NSEvent.SpecialKey, _ modifiers: NSEvent.ModifierFlags) {
    self.init("special:\(special.rawValue)", modifiers)
  }

  init(_ event: NSEvent) {
    if let special = event.specialKey,
      [.upArrow, .downArrow, .leftArrow, .rightArrow].contains(special)
    {
      self.init(special, event.modifierFlags)
    } else {
      self.init(event.charactersIgnoringModifiers?.lowercased() ?? "", event.modifierFlags)
    }
  }
}
