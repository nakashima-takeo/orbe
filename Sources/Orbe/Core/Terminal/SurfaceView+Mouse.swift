import AppKit
import GhosttyKit

/// マウス / スクロール入力を libghostty へ橋渡しする。
extension SurfaceView {
  /// 端末リンクを強制的に外部ブラウザへ渡す修飾組み合わせ（厳密に `⌘⌥` のみ）。
  static func isForceExternalLinkModifiers(_ flags: NSEvent.ModifierFlags) -> Bool {
    flags.intersection([.command, .option, .control, .shift]) == [.command, .option]
  }

  /// 非マウスキャプチャ時かつ厳密に `⌘⌥` のときだけ強制外部リンククリックとして扱う。
  static func shouldMarkForceExternalClick(captured: Bool, flags: NSEvent.ModifierFlags) -> Bool {
    !captured && isForceExternalLinkModifiers(flags)
  }

  /// `⌘⌥+クリック` の微小手ブレと矩形選択ドラッグを分ける距離閾値（pt）。
  static let forceExternalClickJitterThreshold: CGFloat = 3

  /// 押下開始点からの移動が `⌘⌥+クリック` の微小手ブレ範囲内か。
  static func isWithinForceExternalClickJitter(from start: NSPoint, to current: NSPoint) -> Bool {
    hypot(current.x - start.x, current.y - start.y) <= forceExternalClickJitterThreshold
  }

  /// `NSEvent.ModifierFlags` を libghostty の修飾ビットへ変換する。
  static func ghosttyMods(from flags: NSEvent.ModifierFlags) -> ghostty_input_mods_e {
    var m: UInt32 = 0
    if flags.contains(.shift) { m |= GHOSTTY_MODS_SHIFT.rawValue }
    if flags.contains(.control) { m |= GHOSTTY_MODS_CTRL.rawValue }
    if flags.contains(.option) { m |= GHOSTTY_MODS_ALT.rawValue }
    if flags.contains(.command) { m |= GHOSTTY_MODS_SUPER.rawValue }
    if flags.contains(.capsLock) { m |= GHOSTTY_MODS_CAPS.rawValue }
    return ghostty_input_mods_e(rawValue: m)
  }

  func ghosttyMods(_ flags: NSEvent.ModifierFlags) -> ghostty_input_mods_e {
    Self.ghosttyMods(from: flags)
  }

  /// リンク判定（ホバー下線・左クリック）向けに、`⌘⌥` のときだけ `.option` を除いた `.command` 相当へ橋渡しする。
  static func ghosttyLinkAwareMods(from flags: NSEvent.ModifierFlags) -> ghostty_input_mods_e {
    if isForceExternalLinkModifiers(flags) {
      return ghosttyMods(from: flags.subtracting(.option))
    }
    return ghosttyMods(from: flags)
  }

  func ghosttyLinkAwareMods(_ flags: NSEvent.ModifierFlags) -> ghostty_input_mods_e {
    Self.ghosttyLinkAwareMods(from: flags)
  }

  /// 指定された修飾・リンク判定可否・マウスキャプチャ状態から libghostty へ送出する最終修飾値を返す。
  static func resolvedMouseMods(
    flags: NSEvent.ModifierFlags, linkAware: Bool, captured: Bool
  ) -> ghostty_input_mods_e {
    (linkAware && !captured) ? ghosttyLinkAwareMods(from: flags) : ghosttyMods(from: flags)
  }

  /// 左ドラッグ／左クリック解放における強制外部クリック継続可否と送出修飾値を決定する。
  static func resolvedLeftMouseRelease(
    downPoint: NSPoint?,
    currentPoint: NSPoint,
    wasForceExternal: Bool,
    flags: NSEvent.ModifierFlags,
    captured: Bool
  ) -> (fireForceExternal: Bool, mods: ghostty_input_mods_e) {
    let withinJitter =
      downPoint.map { isWithinForceExternalClickJitter(from: $0, to: currentPoint) } ?? true
    let fireForceExternal =
      wasForceExternal && withinJitter
      && shouldMarkForceExternalClick(captured: captured, flags: flags)
    let mods = resolvedMouseMods(flags: flags, linkAware: fireForceExternal, captured: captured)
    return (fireForceExternal, mods)
  }

  var hasActiveLeftMousePress: Bool {
    isLeftMouseDown || hasUnreleasedGhosttyLeftPress
  }

  func resetLeftMouseDownState() {
    isLeftMouseDown = false
    leftMouseDownPoint = nil
    leftMouseDownForceExternal = false
  }

  /// libghostty 側へ未解放のまま残っている左押下を解放する（負座標や次の `mousePos` より先に呼ぶ）。
  func releaseUnreleasedGhosttyLeftPressIfNeeded() {
    guard hasUnreleasedGhosttyLeftPress else { return }
    hasUnreleasedGhosttyLeftPress = false
    guard let surface = surfacePtr else { return }
    _ = ghostty_surface_mouse_button(
      surface, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_LEFT, GHOSTTY_MODS_NONE)
  }

  /// ポインタ・左押下の離脱を単一順序（左押下先行解放 → 必要時 1 回限りの負座標ホバー解除）で処理する。
  func leavePointerInteraction(forceReleaseLeftPress: Bool) {
    let leftPhysicallyDown = (pressedMouseButtons() & 1) != 0
    if forceReleaseLeftPress || !leftPhysicallyDown {
      releaseUnreleasedGhosttyLeftPressIfNeeded()
    }
    resetLeftMouseDownState()
    lastSentMouseMods = nil
    // 物理ドラッグ中の一時フォーカス喪失では未解放フラグとポインタ状態を維持し、物理解放後に回収する。
    guard !hasUnreleasedGhosttyLeftPress else { return }
    let hadPointer = hasPointerInViewport
    hasPointerInViewport = false
    guard hadPointer, let surface = surfacePtr else { return }
    if forceReleaseLeftPress || pressedMouseButtons() == 0,
      !ghostty_surface_mouse_captured(surface)
    {
      ghostty_surface_mouse_pos(surface, -1, -1, GHOSTTY_MODS_NONE)
    }
  }

  private func releaseStaleLeftMousePressIfButtonReleased() {
    guard (pressedMouseButtons() & 1) == 0 else { return }
    releaseUnreleasedGhosttyLeftPressIfNeeded()
    if isLeftMouseDown {
      resetLeftMouseDownState()
    }
  }

  private func ownsPointer(at windowPoint: NSPoint) -> Bool {
    window?.contentView?.hitTest(windowPoint) === self
  }

  private func clearHoverIfPointerLeftToFrontView() {
    guard hasPointerInViewport, !hasActiveLeftMousePress, pressedMouseButtons() == 0 else {
      return
    }
    hasPointerInViewport = false
    lastSentMouseMods = nil
    guard let surface = surfacePtr, !ghostty_surface_mouse_captured(surface) else { return }
    ghostty_surface_mouse_pos(surface, -1, -1, GHOSTTY_MODS_NONE)
  }

  private func mousePos(_ event: NSEvent, linkAware: Bool) {
    let point = convert(event.locationInWindow, from: nil)
    mousePos(point, flags: event.modifierFlags, linkAware: linkAware)
  }

  private func mousePos(_ point: NSPoint, flags: NSEvent.ModifierFlags, linkAware: Bool) {
    guard let surface = surfacePtr else { return }
    let captured = ghostty_surface_mouse_captured(surface)
    let useLinkAware = linkAware && !captured
    let mods = Self.resolvedMouseMods(flags: flags, linkAware: linkAware, captured: captured)
    if useLinkAware, !hasActiveLeftMousePress, lastSentMouseMods != mods {
      // libghostty は同一セル静止中の修飾変化で `link_point` キャッシュをスキップするため、
      // 非押下・非マウスキャプチャ時のみ負座標でキャッシュを無効化してから実座標を再送する。
      ghostty_surface_mouse_pos(surface, -1, -1, mods)
    }
    // ghostty は top-left 原点を期待。NSView は bottom-left なので y を反転。
    ghostty_surface_mouse_pos(surface, point.x, bounds.height - point.y, mods)
    hasPointerInViewport = bounds.contains(point)
    lastSentMouseMods = (useLinkAware && !hasActiveLeftMousePress) ? mods : nil
  }

  override func mouseMoved(with event: NSEvent) {
    releaseStaleLeftMousePressIfButtonReleased()
    guard ownsPointer(at: event.locationInWindow) else {
      clearHoverIfPointerLeftToFrontView()
      return
    }
    mousePos(event, linkAware: true)
  }

  override func mouseDragged(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    let captured = surfacePtr.map(ghostty_surface_mouse_captured) ?? false
    let resolved = Self.resolvedLeftMouseRelease(
      downPoint: leftMouseDownPoint, currentPoint: point,
      wasForceExternal: leftMouseDownForceExternal,
      flags: event.modifierFlags, captured: captured)
    if leftMouseDownForceExternal, let start = leftMouseDownPoint,
      !Self.isWithinForceExternalClickJitter(from: start, to: point)
    {
      leftMouseDownForceExternal = false
    }
    mousePos(point, flags: event.modifierFlags, linkAware: resolved.fireForceExternal)
  }

  override func flagsChanged(with event: NSEvent) {
    super.flagsChanged(with: event)
    guard !hasMarkedText(), !hasActiveLeftMousePress, pressedMouseButtons() == 0,
      let window, window.isKeyWindow, window.firstResponder === self,
      let surface = surfacePtr,
      !ghostty_surface_mouse_captured(surface)
    else { return }
    let windowPoint = window.mouseLocationOutsideOfEventStream
    guard ownsPointer(at: windowPoint) else { return }
    let point = convert(windowPoint, from: nil)
    guard bounds.contains(point) else { return }
    mousePos(point, flags: event.modifierFlags, linkAware: true)
  }

  /// mouseMoved / mouseEntered を受けるための tracking area。これが無いと mouseMoved が
  /// 一切呼ばれず libghostty にマウス位置が伝わらないため、マウスレポート有効な TUI
  /// （Claude Code 等）でクリックするまでスクロールが効かない（位置が viewport 内に
  /// 確立されるまで libghostty はマウスレポートを送らない）。`.inVisibleRect` で
  /// クリップ追従、`.activeAlways` で非キー時もレポートを通す。
  override func updateTrackingAreas() {
    trackingAreas.forEach { removeTrackingArea($0) }
    super.updateTrackingAreas()
    addTrackingArea(
      NSTrackingArea(
        rect: .zero,
        options: [.mouseMoved, .mouseEnteredAndExited, .inVisibleRect, .activeAlways],
        owner: self, userInfo: nil))
  }

  override func mouseEntered(with event: NSEvent) {
    releaseStaleLeftMousePressIfButtonReleased()
    guard ownsPointer(at: event.locationInWindow) else {
      clearHoverIfPointerLeftToFrontView()
      return
    }
    // enter で viewport 内に位置を確立する。マウスレポート送出可否がこの位置に依存する。
    let linkAware = !hasActiveLeftMousePress && pressedMouseButtons() == 0
    mousePos(event, linkAware: linkAware)
  }

  override func mouseExited(with event: NSEvent) {
    hasPointerInViewport = false
    // ドラッグ中は viewport 外でも mouseDragged が来るので送らない。
    guard !hasActiveLeftMousePress, pressedMouseButtons() == 0, let surface = surfacePtr else {
      return
    }
    lastSentMouseMods = nil
    // 負値で viewport を出たことを通知（本家準拠）。
    ghostty_surface_mouse_pos(surface, -1, -1, ghosttyMods(event.modifierFlags))
  }

  override func mouseDown(with event: NSEvent) {
    releaseUnreleasedGhosttyLeftPressIfNeeded()
    resetLeftMouseDownState()
    window?.makeFirstResponder(self)
    let point = convert(event.locationInWindow, from: nil)
    mousePos(point, flags: event.modifierFlags, linkAware: true)
    guard let surface = surfacePtr else { return }
    let captured = ghostty_surface_mouse_captured(surface)
    let isForceExternal = Self.shouldMarkForceExternalClick(
      captured: captured, flags: event.modifierFlags)
    isLeftMouseDown = true
    leftMouseDownPoint = point
    leftMouseDownForceExternal = isForceExternal
    let mods = Self.resolvedMouseMods(
      flags: event.modifierFlags, linkAware: isForceExternal, captured: captured)
    hasUnreleasedGhosttyLeftPress = true
    _ = ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_LEFT, mods)
  }

  override func mouseUp(with event: NSEvent) {
    defer {
      isHandlingForceExternalClick = false
      hasUnreleasedGhosttyLeftPress = false
      resetLeftMouseDownState()
    }
    let point = convert(event.locationInWindow, from: nil)
    guard let surface = surfacePtr else { return }
    let captured = ghostty_surface_mouse_captured(surface)
    let resolved = Self.resolvedLeftMouseRelease(
      downPoint: leftMouseDownPoint, currentPoint: point,
      wasForceExternal: leftMouseDownForceExternal,
      flags: event.modifierFlags, captured: captured)
    mousePos(point, flags: event.modifierFlags, linkAware: resolved.fireForceExternal)
    isHandlingForceExternalClick = resolved.fireForceExternal
    hasUnreleasedGhosttyLeftPress = false
    _ = ghostty_surface_mouse_button(
      surface, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_LEFT, resolved.mods)
  }

  // 右・その他ボタンも surface へ橋渡しする。マウスレポート有効な TUI（tmux/vim/htop）で
  // 右クリック・中クリックを効かせるため。フォーカス移動は左クリックのみ（現状踏襲）。
  override func rightMouseDown(with event: NSEvent) {
    sendMouseButton(GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_RIGHT, event)
  }
  override func rightMouseUp(with event: NSEvent) {
    sendMouseButton(GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_RIGHT, event)
  }
  override func otherMouseDown(with event: NSEvent) {
    sendMouseButton(GHOSTTY_MOUSE_PRESS, Self.mouseButton(event.buttonNumber), event)
  }
  override func otherMouseUp(with event: NSEvent) {
    sendMouseButton(GHOSTTY_MOUSE_RELEASE, Self.mouseButton(event.buttonNumber), event)
  }

  private func sendMouseButton(
    _ state: ghostty_input_mouse_state_e, _ button: ghostty_input_mouse_button_e, _ event: NSEvent
  ) {
    mousePos(event, linkAware: false)
    guard let surface = surfacePtr else { return }
    _ = ghostty_surface_mouse_button(surface, state, button, ghosttyMods(event.modifierFlags))
  }

  /// NSEvent の buttonNumber を libghostty のボタン enum へ（上流 Ghostty.Input.MouseButton 準拠）。
  private static func mouseButton(_ buttonNumber: Int) -> ghostty_input_mouse_button_e {
    switch buttonNumber {
    case 0: return GHOSTTY_MOUSE_LEFT
    case 1: return GHOSTTY_MOUSE_RIGHT
    case 2: return GHOSTTY_MOUSE_MIDDLE
    case 3: return GHOSTTY_MOUSE_EIGHT  // Back
    case 4: return GHOSTTY_MOUSE_NINE  // Forward
    case 5: return GHOSTTY_MOUSE_SIX
    case 6: return GHOSTTY_MOUSE_SEVEN
    case 7: return GHOSTTY_MOUSE_FOUR
    case 8: return GHOSTTY_MOUSE_FIVE
    case 9: return GHOSTTY_MOUSE_TEN
    case 10: return GHOSTTY_MOUSE_ELEVEN
    default: return GHOSTTY_MOUSE_UNKNOWN
    }
  }

  /// delta を pending に蓄積して即 return し、次 run loop tick の合体 flush へ回す。
  /// 重い pty 出力中（IO スレッドが `renderer_state.mutex` を握る状況）に
  /// `ghostty_surface_mouse_scroll` を同期呼び出しすると、mutex 待ちでブロックした隙に
  /// AppKit が後続の scrollWheel を coalescing して delta を取りこぼす。受理を mutex 待ちから
  /// 切り離し、libghostty 呼び出しを次 tick に分離することで併合起点をこのメソッドから消す。
  override func scrollWheel(with event: NSEvent) {
    var x = event.scrollingDeltaX
    var y = event.scrollingDeltaY
    let precision = event.hasPreciseScrollingDeltas
    if precision {
      // トラックパッド等のピクセル単位デルタ。本家同様に主観的な 2x 倍率を掛ける。
      x *= 2
      y *= 2
    }

    pendingScrollX += x
    pendingScrollY += y
    pendingScrollMods = scrollMods(precision: precision, phase: event.momentumPhase)

    guard !scrollFlushScheduled else { return }
    scrollFlushScheduled = true
    DispatchQueue.main.async { [weak self] in self?.flushScroll() }
  }

  /// 蓄積した scroll delta を 1 回の `ghostty_surface_mouse_scroll` で libghostty へ反映する。
  /// scrollWheel も flush も main スレッドなので、呼び出しが mutex 競合でブロックしてもその間に
  /// scrollWheel が再入することはない（イベントはキューに積まれ、解除後に実行・再蓄積される）。
  /// 取りこぼしを消すのはクリア順序ではなく scrollWheel を非ブロック化したこと自体。flush 自身が
  /// ブロックする窓では窓サーバ側の coalescing が残るが、その分は次 flush に合算され遅延に丸まる。
  func flushScroll() {
    scrollFlushScheduled = false
    guard let surface = surfacePtr, pendingScrollX != 0 || pendingScrollY != 0 else { return }

    let x = pendingScrollX
    let y = pendingScrollY
    let mods = pendingScrollMods
    pendingScrollX = 0
    pendingScrollY = 0

    ghostty_surface_mouse_scroll(surface, x, y, mods)
  }

  /// precision/momentum を libghostty の packed `ghostty_input_scroll_mods_t` に詰める。
  /// bit0 = precision、bit1..3 = momentum phase。precision を立てないと libghostty が
  /// ピクセルデルタを行数として解釈してしまい、スクロールが爆速になる。
  private func scrollMods(precision: Bool, phase: NSEvent.Phase) -> ghostty_input_scroll_mods_t {
    var value: Int32 = 0
    if precision { value |= 0b0000_0001 }
    let momentum: ghostty_input_mouse_momentum_e
    switch phase {
    case .began: momentum = GHOSTTY_MOUSE_MOMENTUM_BEGAN
    case .stationary: momentum = GHOSTTY_MOUSE_MOMENTUM_STATIONARY
    case .changed: momentum = GHOSTTY_MOUSE_MOMENTUM_CHANGED
    case .ended: momentum = GHOSTTY_MOUSE_MOMENTUM_ENDED
    case .cancelled: momentum = GHOSTTY_MOUSE_MOMENTUM_CANCELLED
    case .mayBegin: momentum = GHOSTTY_MOUSE_MOMENTUM_MAY_BEGIN
    default: momentum = GHOSTTY_MOUSE_MOMENTUM_NONE
    }
    value |= Int32(momentum.rawValue) << 1
    return value
  }
}
