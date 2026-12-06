import AppKit
import GhosttyKit
import SwiftUI

/// occlusion（可視性）の導出と差分ゲート（純ロジック。差分ゲートは SurfaceVisibilityTests が検証）。
/// libghostty の可視性契約: 不可視で `set_occlusion(false)`（描画停止・端末状態は前進）、
/// 可視復帰で `set_occlusion(true)`（別スレッドで最新の状態から 1 フレーム描く。その結果が layer に載るのは復帰の後）。
struct SurfaceOcclusionGate {
  /// 前回 libghostty へ送った可視値。未送信は nil で初回は必ず送る——renderer の visible
  /// 初期値は true のため、描かない状態で生まれる surface（遅延 mount）には false を届ける必要がある。
  private(set) var lastSent: Bool?

  /// 「器が描くと渡した AND ウィンドウ可視」の合成。window 未接続（デタッチ中）・器が描かないと渡した（見せていない兄弟・
  /// 隠れた器）・ウィンドウ occluded（最小化・別 Space）のいずれかで不可視。
  static func derive(inWindow: Bool, wantsRendering: Bool, windowVisible: Bool) -> Bool {
    inWindow && wantsRendering && windowVisible
  }

  /// desired を送るべきか判定し、送るなら記録する（同値スキップの差分ゲート・冪等）。
  mutating func shouldSend(_ desired: Bool) -> Bool {
    guard desired != lastSent else { return false }
    lastSent = desired
    return true
  }
}

/// libghostty surface を 1 つ埋め込む NSView。
/// 描画は libghostty が Metal で行い、本 View は入力・サイズ・フォーカスを surface へ橋渡しする。
final class SurfaceView: NSView {
  private var surface: ghostty_surface_t?
  /// occlusion 差分ゲート（前回送信値）。読み書きは main のみ（syncOcclusion 経由）。
  private var occlusionGate = SurfaceOcclusionGate()
  /// 描くか。器（`GroupFacesView`）が渡す。自分や祖先の隠れ状態からは導かない——エディターに覆われて隠れている間も描き続け、
  /// 見せた最初のフレームに最新の描画結果を出すため。
  var wantsRendering = false {
    didSet {
      if wantsRendering != oldValue { syncOcclusion() }
    }
  }
  /// 所属 window の通知購読（occlusion・key の得失）。viewDidMoveToWindow で付け替える。
  private var windowObservers: [NSObjectProtocol] = []
  /// 所属タブ。シェルが報告した事実（タイトル・cwd）と閉鎖要求の通知先。
  weak var tab: TerminalTab?
  var suppressTitleNotification = false
  /// シェルが報告するタイトル（OSC 0/2）。タブ表示に使う。
  var title: String = "" {
    didSet {
      if !suppressTitleNotification, title != oldValue { tab?.titleChanged() }
    }
  }
  /// シェルが OSC 7 で報告した現在の cwd（永続の保存値）。
  var currentPwd: String? {
    didSet {
      if currentPwd != oldValue { notifyPwdChanged(from: oldValue) }
    }
  }
  /// 起動 cwd（surface を working_directory 付きで起こす）。
  let initialCwd: String
  /// 起動時にシェルの代わりに走らせるコマンド（エージェント起動タブ）。
  var initialCommand: String?
  /// 起動時に追加する環境変数（エージェント起動タブの login PATH・Orbe runtime 契約）。
  var initialEnv: [String: String] = [:]

  /// 内部の surface ハンドル（制御チャネルの読み書きが参照する）。
  var surfacePtr: ghostty_surface_t? { surface }

  /// pty の前面のプロセスグループ（libghostty が pty の親側で `tcgetpgrp` する）。surface が無い・取れなければ nil。
  var foregroundProcessGroup: pid_t? {
    guard let surface else { return nil }
    let group = ghostty_surface_foreground_pid(surface)
    return group > 0 ? pid_t(truncatingIfNeeded: group) : nil
  }

  // MARK: - スクロールバー状態（更新ロジックは SurfaceView+Scrollbar.swift。ラップ層が読む）

  /// libghostty が報告する scrollback の状態。未報告なら nil。更新は updateScrollbar 経由のみ。
  var scrollbar: ScrollbarState?
  /// セルのポイント寸法。行↔ピクセル換算に使う。更新は updateCellSize 経由のみ。
  var cellSize: CGSize = .zero
  /// scrollbar / cellSize が更新されたとき呼ばれる（SurfaceScrollView が同期する）。
  var onScrollbarUpdate: (() -> Void)?

  // MARK: - スクロール pending（蓄積 + 合体 flush。挙動は SurfaceView+Mouse.swift）

  /// `scrollWheel` で受理した delta を次 tick の flush まで貯める累積（precision 時 2x 適用後）。
  /// main(AppKit) スレッド上でのみ読み書きする。
  var pendingScrollX: Double = 0
  var pendingScrollY: Double = 0
  /// flush で libghostty へ渡す scroll mods（最新の `scrollMods(...)` 値で上書き）。
  var pendingScrollMods = ghostty_input_scroll_mods_t()
  /// flush の多重スケジュール防止フラグ。同一 tick の N 回受理を 1 回の flush に畳む。
  var scrollFlushScheduled = false
  /// 左 `mouseUp` で `⌘⌥+クリック` を libghostty へ渡している同期実行中のみ true。
  var isHandlingForceExternalClick = false
  /// 直前に `ghostty_surface_mouse_pos` へ送った修飾値。静止ポインタでの修飾変化再評価に使う。
  var lastSentMouseMods: ghostty_input_mods_e?
  /// 左ボタン押下中（`mouseDown`〜`mouseUp` / 異常離脱）か。
  var isLeftMouseDown = false
  /// libghostty へ左 `PRESS` を送出して以降、まだ `RELEASE` を送っていないか。
  var hasUnreleasedGhosttyLeftPress = false
  /// 左ボタン押下開始点（ビュー座標）。`⌘⌥+クリック` 微小ブレと矩形ドラッグの境界に使う。
  var leftMouseDownPoint: NSPoint?
  /// 現在の左ボタン押下が非キャプチャ `⌘⌥` リンククリック候補として継続中か。
  var leftMouseDownForceExternal = false
  /// 直前のマウス位置送信でポインタがビューポート内にあったか（前面ビュー遮蔽・離脱時の 1 回限り解除に使う）。
  var hasPointerInViewport = false
  /// 物理マウスボタン押下状態の取得口（テストで物理ドラッグ中のフォーカス喪失を再現するために差し替える）。
  var pressedMouseButtons: () -> Int = { NSEvent.pressedMouseButtons }
  private var isSurfaceFocused = false

  /// 任意位置へスクロールさせる（NSScrollView ラップ層のドラッグから呼ぶ）。
  func scrollToRow(_ row: Int) {
    surfaceBinding("scroll_to_row:\(row)")
  }

  /// surface の userdata（不透明ポインタ）から SurfaceView を復元する。
  /// クリップボード等のコールバックが対象 surface を特定するのに使う。
  static func from(_ userdata: UnsafeMutableRawPointer) -> SurfaceView {
    Unmanaged<SurfaceView>.fromOpaque(userdata).takeUnretainedValue()
  }

  init(frame: NSRect, cwd: String) {
    initialCwd = cwd
    super.init(frame: frame)
    // wantsLayer は立てない。libghostty の Metal レンダラが自前の IOSurfaceLayer を
    // 代入してから wantsLayer=true を立てることで view を layer-hosting にする
    // （順序が逆だと layer-backed になり、IOSurfaceLayer の暗黙アニメ無効化が効かず
    // スクロールがカクつく）。cf. ghostty の src/renderer/Metal.zig。
    registerForDraggedTypes([.fileURL])
  }
  required init?(coder: NSCoder) { fatalError("not supported") }

  override var acceptsFirstResponder: Bool { true }

  // MARK: - ライフサイクル

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    rewireWindowObservers()
    guard let win = window else {
      leavePointerInteraction(forceReleaseLeftPress: true)
      syncOcclusion()  // デタッチ（WS 切替）。不可視を送って描画を止める。
      // 祖先ごと外されると AppKit は resignFirstResponder を呼ばずに first responder を窓へ移すので、ここで導き直す。
      syncFocus()
      return
    }
    guard surface == nil else {
      // 再アタッチ（タブ切替等）。detach 中のリサイズで狂った scale/size を実 window 値で再同期。
      updateSize()
      syncOcclusion()
      syncFocus()
      return
    }
    createSurface(in: win)
  }

  /// window の通知購読を付け替える（旧 window の購読を解除・新 window を購読）。
  private func rewireWindowObservers() {
    windowObservers.forEach { NotificationCenter.default.removeObserver($0) }
    windowObservers = []
    guard let win = window else { return }
    let center = NotificationCenter.default
    windowObservers = [
      center.addObserver(
        forName: NSWindow.didChangeOcclusionStateNotification, object: win, queue: .main
      ) { [weak self] _ in self?.syncOcclusion() }
    ]
    windowObservers.append(
      center.addObserver(
        forName: NSWindow.didBecomeKeyNotification, object: win, queue: .main
      ) { [weak self] _ in self?.syncFocus() })
    windowObservers.append(
      center.addObserver(
        forName: NSWindow.didResignKeyNotification, object: win, queue: .main
      ) { [weak self] _ in self?.handleWindowResignKey() })
  }

  /// surface を生成する（初回の window 参加時に一度だけ）。
  private func createSurface(in win: NSWindow) {
    var sc = ghostty_surface_config_new()
    sc.platform_tag = GHOSTTY_PLATFORM_MACOS
    sc.platform.macos.nsview = Unmanaged.passUnretained(self).toOpaque()
    sc.userdata = Unmanaged.passUnretained(self).toOpaque()  // コールバックから自分を復元
    sc.scale_factor = win.backingScaleFactor
    // font_size 0 = config の font-size を使う（キュレート既定）。

    // cwd / 起動コマンド / 環境変数はタブが確定した値をそのまま渡す。ポインタは
    // ghostty_surface_new 呼び出し中だけ有効——strdup で固定し呼び出し後に解放する。
    var owned: [UnsafeMutablePointer<CChar>] = []
    defer { owned.forEach { free($0) } }
    func retain(_ s: String) -> UnsafePointer<CChar> {
      let p = strdup(s)!
      owned.append(p)
      return UnsafePointer(p)
    }
    sc.working_directory = retain(initialCwd)
    if let command = initialCommand { sc.command = retain(command) }
    var envs = initialEnv.map { ghostty_env_var_s(key: retain($0.key), value: retain($0.value)) }
    let surf: ghostty_surface_t? = envs.withUnsafeMutableBufferPointer { buf in
      if let base = buf.baseAddress, buf.count > 0 {
        sc.env_vars = base
        sc.env_var_count = buf.count
      }
      return ghostty_surface_new(Ghostty.shared.app, &sc)
    }
    guard let surf else { return }
    surface = surf
    syncColorScheme()  // light:/dark: テーマ解決に現在の外観を通知（初期 LIGHT のままだと白くなる）
    syncFocus()
    Ghostty.shared.register(surf, view: self)
    updateSize()
    // 生成時同期。renderer の visible 初期値は true のため、描かない状態で生まれた surface には初回送信で false を届ける。
    syncOcclusion()
    Ghostty.shared.tick()
  }

  // MARK: - 可視性（occlusion）同期

  /// 可視性の合成値を libghostty へ差分同期する choke-point。器が渡す「描くか」の変化（タブ切替・器の隠れ）・
  /// WS 切替（デタッチ/再アタッチ）・ウィンドウ occlusion 変化・surface 生成の全経路がここへ集約される。
  /// 可視へ転じたときは `updateSize()` を無条件再アサートし、setFrameSize が届かない可視化経路でもサイズ再収束を保証する
  /// （ゼロサイズ surface は stale contents すら描かず完全透明になるため）。
  private func syncOcclusion() {
    dispatchPrecondition(condition: .onQueue(.main))  // 前回送信値の一貫性のため main 固定
    guard let surface else { return }  // 未生成。初回送信は生成時の syncOcclusion が担う
    let desired = SurfaceOcclusionGate.derive(
      inWindow: window != nil,
      wantsRendering: wantsRendering,
      windowVisible: window?.occlusionState.contains(.visible) ?? false)
    guard occlusionGate.shouldSend(desired) else { return }
    ghostty_surface_set_occlusion(surface, desired)
    if desired { updateSize() }
  }

  /// `theme = light:...,dark:...` を解決させるため、現在の effectiveAppearance を surface へ通知する。
  /// ホストが通知しないと libghostty は LIGHT 既定のままになる。
  private func syncColorScheme() {
    guard let surface else { return }
    let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    ghostty_surface_set_color_scheme(
      surface, dark ? GHOSTTY_COLOR_SCHEME_DARK : GHOSTTY_COLOR_SCHEME_LIGHT)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    syncColorScheme()  // システムのライト/ダーク切替に追従
  }

  override func viewDidHide() {
    super.viewDidHide()
    leavePointerInteraction(forceReleaseLeftPress: true)
  }

  deinit {
    windowObservers.forEach { NotificationCenter.default.removeObserver($0) }
    if let surface {
      Ghostty.shared.unregister(surface)
      ghostty_surface_free(surface)
    }
  }

  // MARK: - サイズ / スケール

  /// AppKit bounds（ポイント）と scale から libghostty へ渡すピクセルサイズを導出する。
  /// レイアウト途中の不正・ゼロ面積フレーム（負・NaN・∞・ゼロ）は nil（＝サーフェスへ渡さない）。
  /// libghostty は非負・非ゼロ面積・確定 scale を事前条件とする。
  static func surfacePixels(bounds: CGSize, scale: CGFloat) -> (width: UInt32, height: UInt32)? {
    guard scale > 0, bounds.width > 0, bounds.height > 0 else { return nil }
    let w = (bounds.width * scale).rounded(.down)
    let h = (bounds.height * scale).rounded(.down)
    guard w.isFinite, h.isFinite, w >= 1, h >= 1 else { return nil }
    return (UInt32(w), UInt32(h))
  }

  /// point↔pixel 変換のスケール。window 未接続時は Retina(2x) を仮定する。
  /// updateSize（point→pixel）と updateCellSize（pixel→point）が対で参照する単一の既定値。
  var backingScale: CGFloat { window?.backingScaleFactor ?? 2 }

  private func updateSize() {
    dispatchPrecondition(condition: .onQueue(.main))  // surface 操作は main 固定（外部契約）
    guard let surface else { return }
    let scale = backingScale
    // 中間の不正／ゼロ面積フレームは C API へ渡さない。settle 後の有効フレームで後着更新される。
    guard let px = Self.surfacePixels(bounds: bounds.size, scale: scale) else { return }
    ghostty_surface_set_content_scale(surface, scale, scale)
    ghostty_surface_set_size(surface, px.width, px.height)
  }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    updateSize()
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    // 本家パリティ: libghostty が代入した IOSurfaceLayer の contentsScale を実 window 値へ
    // 同期する（暗黙アニメを切って即時反映）。cf. ghostty SurfaceView_AppKit.swift。
    if let window {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      layer?.contentsScale = window.backingScaleFactor
      CATransaction.commit()
    }
    updateSize()  // Retina ⇔ 1x のディスプレイ間移動に scale を追従させる
  }

  // MARK: - フォーカス

  private func setSurfaceFocus(_ focused: Bool) {
    guard let surface else { return }
    let wasFocused = isSurfaceFocused
    isSurfaceFocused = focused
    ghostty_surface_set_focus(surface, focused)
    if !wasFocused && focused {
      releaseDeferredGhosttyLeftPressIfButtonReleased()
    } else if wasFocused && !focused {
      leavePointerInteraction(forceReleaseLeftPress: false)
    }
  }

  /// 窓の非キー化時にフォーカスを同期し、非フォーカス露出端末のリンクホバーも 1 回限り解除する。
  private func handleWindowResignKey() {
    let wasFocused = isSurfaceFocused
    syncFocus()
    if !wasFocused, !isHiddenOrHasHiddenAncestor, hasPointerInViewport || hasActiveLeftMousePress {
      leavePointerInteraction(forceReleaseLeftPress: false)
    }
  }

  /// 端末へ伝えるフォーカス（first responder かつ窓が key）を今の事実から導いて送る。
  /// 喪失遷移時のホバー解除は `isSurfaceFocused` 差分ゲートで 1 回だけ行う。
  private func syncFocus() {
    setSurfaceFocus(window?.isKeyWindow == true && window?.firstResponder === self)
  }

  override func becomeFirstResponder() -> Bool {
    let result = super.becomeFirstResponder()
    if result { syncFocus() }
    return result
  }
  override func resignFirstResponder() -> Bool {
    // この最中は window.firstResponder がまだ自分なので、導かずに false を送る。
    setSurfaceFocus(false)
    return super.resignFirstResponder()
  }

  // MARK: - surface バインディング

  /// surface へ binding action 文字列を送る汎用ディスパッチャ（chrome/search/scroll から使う）。
  func surfaceBinding(_ cmd: String) {
    guard let surface else { return }
    cmd.withCString { _ = ghostty_surface_binding_action(surface, $0, UInt(cmd.utf8.count)) }
  }

  /// 所属ウィンドウの背景透過ホルダー（`WindowController` 所有）。浮遊 popup（検索バー・補完）を
  /// 均一ガラスへ乗せる単一注入点。窓の delegate（= WindowController）から解決し、窓に未参加や
  /// 解決不能なら nil（呼び出し側は不透明既定へフォールバック）。
  var chromeTranslucency: ChromeTranslucency? {
    (window?.delegate as? WindowController)?.chromeTranslucency
  }

  /// 所属ウィンドウの現在言語ホルダー（`WindowController` 所有）。浮遊 popup（検索バー）を選択言語で描き、
  /// 設定切替へ一斉追従させる単一注入点。窓の delegate（= WindowController）から解決し、解決不能なら nil。
  var localization: LocalizationStore? {
    (window?.delegate as? WindowController)?.localization
  }

  // MARK: - スクロールバック検索の状態（メソッド実体は SurfaceView+Search.swift）

  var searchBar: SearchBar?
  var searchSelected: Int?
  var searchTotal: Int?

  // MARK: - 補完ドロップダウン（メソッド実体は SurfaceView+Completion.swift）

  /// 補完 popup（非 nil=表示中）と非同期取得の状態（requestSeq=stale ガード・appliedSeq=反映済み token〔不一致中は accept 退避〕・debounce=取得ワーク）。
  var completion: CompletionController?
  var completionCard: NSHostingView<CompletionSideCard>?
  var completionRequestSeq = 0
  var completionAppliedSeq = 0
  var completionDebounce: DispatchWorkItem?

  /// Enter 確定（advance=false）直後の buffer/cursor スナップショット。以後の completion_update が
  /// これと完全一致（＝確定以降なにも変化していない）の間は popup を再表示しない（再表示ループを断つ）。
  /// buffer/cursor が動くか completionEnd で掃除され nil に戻る。
  var completionSuppressed: (buffer: String, cursor: Int)?

  // MARK: - IME（preedit / 確定）の状態。プロトコル実装は SurfaceView+IME.swift

  /// IME 変換中の未確定文字列（preedit）。空なら非 composition 中。
  var markedText = NSMutableAttributedString()
  /// keyDown 中だけ非 nil。interpretKeyEvents が呼ぶ insertText の確定文字を貯める。
  var keyTextAccumulator: [String]?
  /// 変換中の ⌘ キーを IME へ渡している最中か、その間にキー割り当てのコマンドが届いたか（`InputMethodKeyEquivalents`）。
  var offeringKeyEquivalent = false
  var commandArrivedWhileOffering = false
  /// 入力の仕組みとの窓口。テストは偽の IME に差し替える。
  lazy var textInputContext: NSTextInputContext? = NSTextInputContext(client: self)
  override var inputContext: NSTextInputContext? { textInputContext }
}
