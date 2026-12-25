import AppKit

/// ポインタの形・⌘ の URL の下線・俯瞰と絵の差し込みのホバー。どれも窓のポインタの位置から、最前面の view がポインタを
/// 持つかを 1 つの判定で決め、点の下の並びの当たりを 1 回だけ引いて、形とホバーで共有する。ポインタの出来事と引き直しは
/// 置き場のポインタの処理（→ `SurfacePlace.pointerScope`）の中で行う——中で起きた確定は引き直しの印を付けず、引き直しは
/// 入れ子にならない。
extension MetalTextView {
  /// ポインタの形と、本体の上のポインタ（つまみの見え隠れと帯・つまみの濃さ）。ドラッグ中も出入りを受ける——つまみを
  /// 押したまま本体の外で離せば、つまみが消える。
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
    addTrackingArea(
      NSTrackingArea(
        rect: .zero,
        options: [
          .cursorUpdate, .mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect,
          .enabledDuringMouseDrag,
        ],
        owner: self))
  }

  /// 窓の点の下の並びの当たり——点が自分の矩形の中で、窓の hit-test がその点で自分（か配下）に解けるときだけ引く（矩形の外
  /// では hit-test を呼ばない）。tracking area は重なった view を考慮しないので、手前に重なる view の下では nil——ポインタは
  /// 最前面の view が持つ。
  private func ownedHit(at windowPoint: NSPoint) -> StackHit? {
    let point = convert(windowPoint, from: nil)
    guard let place, bounds.contains(point),
      frontmostView(at: windowPoint)?.isDescendant(of: self) == true
    else { return nil }
    return place.stack.hit(at: point)
  }

  /// 当たり `hit`（ポインタを持たなければ nil）でポインタの形と ⌘ の URL の下線を出す（面の並びの見出し・絵だけの区画・境・
  /// つまみの上は、並びが決めた形）。戻り値はポインタを持ったか。
  @discardableResult
  private func trackPointer(
    at windowPoint: NSPoint, hit: StackHit?, flags: NSEvent.ModifierFlags
  ) -> Bool {
    let stacked = hit.flatMap { place?.stack.cursor(for: $0) }
    let under = stacked == nil ? hit?.surface : nil
    for surface in place?.surfaces ?? [] where surface !== under { surface.setLinkPointer(nil) }
    if let stacked {
      stacked.set()
      return true
    }
    guard let under else { return false }
    pointer.updatePointer(at: windowPoint, flags: flags, of: under, in: self)
    return true
  }

  override func cursorUpdate(with event: NSEvent) {
    guard let place else { return }
    place.inputScope {
      place.pointerScope {
        let isSyntheticCursorUpdate = event.type == .cursorUpdate
        let windowPoint =
          isSyntheticCursorUpdate
          ? (window?.mouseLocationOutsideOfEventStream ?? event.locationInWindow)
          : event.locationInWindow
        let flags = isSyntheticCursorUpdate ? currentModifierFlags() : event.modifierFlags
        let hit = ownedHit(at: windowPoint)
        trackPointer(at: windowPoint, hit: hit, flags: flags)
        syncHoveredLink(at: windowPoint, hit: hit, flags: flags)
        place.notePointerTargets()
      }
    }
  }

  override func mouseMoved(with event: NSEvent) {
    guard let place else { return }
    place.inputScope {
      place.pointerScope {
        let hit = ownedHit(at: event.locationInWindow)
        let inside = trackPointer(at: event.locationInWindow, hit: hit, flags: event.modifierFlags)
        let effectiveHit = inside ? hit : nil
        hover(at: event.locationInWindow, hit: effectiveHit)
        syncHoveredLink(at: event.locationInWindow, hit: effectiveHit, flags: event.modifierFlags)
        place.notePointerTargets()
      }
    }
  }

  override func mouseEntered(with event: NSEvent) {
    guard let place else { return }
    place.inputScope {
      place.pointerScope {
        let flags =
          event.type == .mouseEntered
            && event.modifierFlags.isDisjoint(with: .deviceIndependentFlagsMask)
          ? currentModifierFlags() : event.modifierFlags
        let hit = ownedHit(at: event.locationInWindow)
        let inside = trackPointer(at: event.locationInWindow, hit: hit, flags: flags)
        let effectiveHit = inside ? hit : nil
        hover(at: event.locationInWindow, hit: effectiveHit)
        syncHoveredLink(at: event.locationInWindow, hit: effectiveHit, flags: flags)
        place.notePointerTargets()
      }
    }
  }

  override func mouseExited(with event: NSEvent) {
    guard let place else { return }
    place.inputScope {
      place.pointerScope {
        for surface in place.surfaces { surface.setLinkPointer(nil) }
        hover(at: event.locationInWindow, hit: nil)
        clearHoveredLink()
        place.notePointerTargets()
      }
    }
  }

  /// 窓の今のポインタの位置で、ポインタの形とホバーを引き直す（ポインタの下で押せる場所が動いた）。tracking area と同じく
  /// key window のときだけポインタを持ち、手前に重なる view の下では持たない。ポインタの処理の中からは引き直さない。
  /// `shown` は呼び手が求めた並びの見せ方（→ `SurfacePlace.pointerScope`）。
  func refreshPointer(at shown: StackShown? = nil) {
    guard let place, !place.isRefreshingPointer, let window else { return }
    place.pointerScope(shown: shown) {
      let windowPoint = window.mouseLocationOutsideOfEventStream
      let flags = currentModifierFlags()
      let hit = window.isKeyWindow ? ownedHit(at: windowPoint) : nil
      let inside =
        window.isKeyWindow && trackPointer(at: windowPoint, hit: hit, flags: flags)
      let effectiveHit = inside ? hit : nil
      hover(at: windowPoint, hit: effectiveHit)
      syncHoveredLink(at: windowPoint, hit: effectiveHit, flags: flags)
      place.notePointerTargets()
    }
  }

  /// 俯瞰の上のポインタと、押せる場所のホバー（絵の差し込みの押せる場所と、面の並びが描く絵の押せる場所）。`hit` は点の下の
  /// 並びの当たり（ポインタを持たなければ nil）。出すきっかけは呼び手が決める——出来事の入口はポインタの形・下線とまとめて
  /// 処理の終わり、出す 1 か所の引き直しはその出す 1 回。引いた後に、ポインタの下で当たりの変わりうるものを持つかを覚える。
  private func hover(at windowPoint: NSPoint, hit: StackHit?) {
    let point = convert(windowPoint, from: nil)
    overview.pointerMoved(to: point, inside: hit != nil)
    let stackHovered = place?.stack.hover(at: hit != nil ? point : nil, hit: hit)
    let under = place?.stack.press?.isDivider != true ? hit?.surface : nil
    for surface in place?.surfaces ?? [] where surface !== under && surface !== stackHovered {
      surface.hover(at: nil)
    }
    under?.hover(at: under?.local(point))
    place?.notePointerTargets()
  }

  override func flagsChanged(with event: NSEvent) {
    guard let window, let place else { return super.flagsChanged(with: event) }
    place.inputScope {
      place.pointerScope {
        let windowPoint = window.mouseLocationOutsideOfEventStream
        let hit = ownedHit(at: windowPoint)
        trackPointer(at: windowPoint, hit: hit, flags: event.modifierFlags)
        syncHoveredLink(at: windowPoint, hit: hit, flags: event.modifierFlags)
        place.notePointerTargets()
      }
    }
    super.flagsChanged(with: event)
  }

  /// 全ポインタ入口から呼ばれる単一のホバーリンク解決点（PR 概要 → PR コメント → コード本文 `⌘` ホバー）。
  private func syncHoveredLink(
    at windowPoint: NSPoint, hit: StackHit?, flags: NSEvent.ModifierFlags
  ) {
    guard let place, let window, window.isKeyWindow,
      NSEvent.pressedMouseButtons == 0,
      place.stack.press == nil,
      pointer.drag == nil,
      let hit
    else {
      clearHoveredLink()
      return
    }
    let resolved: HoveredLinkState?
    if let (_, button) = place.stack.button(for: hit), let preview = button.linkPreview {
      resolved = HoveredLinkState(url: preview, requiresCommand: false)
    } else if let under = hit.surface,
      let found = pointer.hoveredLink(at: windowPoint, flags: flags, of: under, in: self)
    {
      resolved = HoveredLinkState(url: found.url, requiresCommand: found.requiresCommand)
    } else {
      resolved = nil
    }
    guard let next = resolved else {
      clearHoveredLink()
      return
    }
    let targetHost = hit.surface?.host ?? place.stack.host ?? place.keySurface?.host
    if let previousHost = lastHoveredLinkHost, previousHost !== targetHost {
      previousHost.hoveredLinkDidChange(nil, at: nil)
    }
    hoveredLink = next
    lastHoveredLinkHost = targetHost
    targetHost?.hoveredLinkDidChange(next.url, at: windowPoint)
  }

  func clearHoveredLink() {
    guard hoveredLink != nil else { return }
    hoveredLink = nil
    let host = lastHoveredLinkHost ?? place?.stack.host ?? place?.keySurface?.host
    lastHoveredLinkHost = nil
    host?.hoveredLinkDidChange(nil, at: nil)
  }

  func clearCommandHoveredLink() {
    guard hoveredLink?.requiresCommand == true else { return }
    clearHoveredLink()
  }

  // MARK: - マウスの押下・ドラッグ・離し

  /// 面の並びの上の押下は、IME が使う押下も含めて、どこを押しても並びの受け手へ利用者の操作として知らせる。変換中はまず IME へ
  /// 渡す（IME が使わなければ、クリックの入口が変換を確定する）。俯瞰の上の押下は俯瞰が受ける
  /// （テキストの選択・ドラッグ＆ドロップは始まらない）。面の並びの見出し・絵だけの区画・境・つまみの上の押下は並びが受け、
  /// 離すまでの出来事も並びが受ける。区画の中身の面へは、面の座標の点で渡す。メニューの無い所の ⌃クリックもここへ届くので、
  /// ⌃ を押した押下ではキーの行き先を移さない。焦点を取らない所（→ `takesNoFocus(at:)`）の
  /// 押下は、窓からは焦点を取らない子 `FocuslessHitView` を経て届く。
  override func mouseDown(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    userDidInput(on: place?.surface(at: point))
    if composing, inputContext?.handleEvent(event) == true { return }
    if let place {
      let stack = place.stack
      let isStackLinkPress =
        !event.modifierFlags.contains(.control)
        && stack.button(for: stack.hit(at: point))?.1.linkPreview != nil
      var used = false
      place.inputScope { used = stack.mouseDown(event, at: point) }
      if used {
        if !isStackLinkPress { clearHoveredLink() }
        pointer.cancel()
        return
      }
    }
    guard let surface = place?.surface(at: point) else {
      clearHoveredLink()
      pointer.cancel()
      return
    }
    if pointer.surface !== surface { pointer.cancel() }
    pointer.surface = surface
    surface.input {
      if overview.mouseDown(at: point) {
        clearHoveredLink()
        return
      }
      let localPoint = surface.local(point)
      let target = surface.target(at: localPoint)
      if !isLinkPress(target: target, localPoint: localPoint, event: event, on: surface) {
        clearHoveredLink()
      }
      if !event.modifierFlags.contains(.control) { place?.press(surface, target) }
      pointer.mouseDown(event, in: self, target: target)
    }
  }

  private func isLinkPress(
    target: SurfaceTarget, localPoint: CGPoint, event: NSEvent, on surface: MetalTextSurface
  ) -> Bool {
    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
    guard !flags.contains(.control) else { return false }
    switch target {
    case .button(_, let button):
      return button.linkPreview != nil
    case .body:
      return flags.intersection([.command, .shift, .option]) == .command && event.clickCount == 1
        && surface.focused && surface.hit(localPoint)?.area == .text
        && surface.link(at: localPoint) != nil
    case .leadingMark, .foldBand, .gutterButton, .numberSelect, .rowBand, .gutterSpace, .field,
      .zoneText, .zoneSpace:
      return false
    }
  }

  override func mouseDragged(with event: NSEvent) {
    if composing, inputContext?.handleEvent(event) == true { return }
    clearHoveredLink()
    let point = convert(event.locationInWindow, from: nil)
    if let place, place.stack.press != nil {
      place.inputScope { _ = place.stack.mouseDragged(to: point) }
      return
    }
    guard let surface = activePointerSurface() else { return }
    surface.input {
      if overview.mouseDragged(to: point) { return }
      pointer.mouseDragged(event, in: self)
    }
  }

  override func mouseUp(with event: NSEvent) {
    if composing, inputContext?.handleEvent(event) == true { return }
    let point = convert(event.locationInWindow, from: nil)
    if let place, place.stack.press != nil {
      place.inputScope { _ = place.stack.mouseUp(at: point) }
      return
    }
    guard let surface = activePointerSurface() else { return }
    var linkToOpen: String?
    surface.input {
      if overview.mouseUp(at: point) { return }
      linkToOpen = pointer.mouseUp(event, in: self)
    }
    if let linkToOpen {
      clearHoveredLink()
      surface.host?.openLink(linkToOpen)
    }
  }

  /// ドラッグ中の面が生存してこの view の置き場に載っていれば返し、外れていればポインタと俯瞰の操作を打ち切る。
  private func activePointerSurface() -> MetalTextSurface? {
    guard let surface = pointer.surface, let place, surface.place === place, !surface.isClosed
    else {
      pointer.cancel()
      pointer.surface = nil
      overview.cancel()
      return nil
    }
    return surface
  }
}
