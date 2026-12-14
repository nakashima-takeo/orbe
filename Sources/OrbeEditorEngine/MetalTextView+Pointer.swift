import AppKit

/// ポインタの形・⌘ の URL の下線・俯瞰と絵の差し込みのホバー。どれも窓のポインタの位置から、最前面の view がポインタを
/// 持つかを 1 つの判定で決めて引く。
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

  /// 窓の hit-test がその点で自分（か配下）に解けるか。tracking area は重なった view を考慮しないので、手前に重なる
  /// view の下では、ポインタの形も俯瞰のホバーも出さない——ポインタは最前面の view が持つ。
  private func ownsPointer(at windowPoint: NSPoint) -> Bool {
    window?.contentView?.hitTest(windowPoint)?.isDescendant(of: self) == true
  }

  /// 最前面のときだけポインタの形と ⌘ の URL の下線を出す（面の並びの見出し・絵だけの区画・境・つまみの上は、並びが決めた
  /// 形）。戻り値はポインタを持ったか。
  @discardableResult
  private func trackPointer(at windowPoint: NSPoint, flags: NSEvent.ModifierFlags) -> Bool {
    let point = convert(windowPoint, from: nil)
    let owns = ownsPointer(at: windowPoint)
    let stacked = owns ? place?.stack.cursor(at: point) : nil
    let under = owns && stacked == nil ? place?.surface(at: point) : nil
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
    place?.inputScope { trackPointer(at: event.locationInWindow, flags: event.modifierFlags) }
  }

  override func mouseMoved(with event: NSEvent) {
    place?.inputScope {
      let inside = trackPointer(at: event.locationInWindow, flags: event.modifierFlags)
      hover(at: event.locationInWindow, inside: inside)
    }
  }

  override func mouseEntered(with event: NSEvent) {
    let inside = ownsPointer(at: event.locationInWindow)
    place?.inputScope { hover(at: event.locationInWindow, inside: inside) }
  }

  override func mouseExited(with event: NSEvent) {
    place?.inputScope {
      for surface in place?.surfaces ?? [] { surface.setLinkPointer(nil) }
      hover(at: event.locationInWindow, inside: false)
    }
  }

  /// 窓の今のポインタの位置で、ポインタの形とホバーを引き直す（ポインタの下で押せる場所が動いた）。tracking area と同じく
  /// key window のときだけポインタを持ち、手前に重なる view の下では持たない。
  func refreshPointer() {
    guard !refreshingPointer, let window else { return }
    refreshingPointer = true
    defer { refreshingPointer = false }
    let windowPoint = window.mouseLocationOutsideOfEventStream
    let inside =
      window.isKeyWindow && trackPointer(at: windowPoint, flags: NSEvent.modifierFlags)
    hover(at: windowPoint, inside: inside)
  }

  /// 俯瞰の上のポインタと、押せる場所のホバー（絵の差し込みの押せる場所と、面の並びが描く絵の押せる場所）。出すきっかけは
  /// 呼び手が決める——出来事の入口はポインタの形・下線とまとめて処理の終わり、Orbe から始まる `refreshPointer` は runloop の
  /// 1 周の終わり。
  private func hover(at windowPoint: NSPoint, inside: Bool) {
    let wasRefreshing = refreshingPointer
    refreshingPointer = true
    defer { refreshingPointer = wasRefreshing }
    let point = convert(windowPoint, from: nil)
    overview.pointerMoved(to: point, inside: inside)
    let stackHovered = place?.stack.hover(at: inside ? point : nil)
    let under =
      inside && place?.stack.press?.isDivider != true ? place?.surface(at: point) : nil
    for surface in place?.surfaces ?? [] where surface !== under && surface !== stackHovered {
      surface.hover(at: nil)
    }
    under?.hover(at: under?.local(point))
  }

  override func flagsChanged(with event: NSEvent) {
    guard let window else { return super.flagsChanged(with: event) }
    place?.inputScope {
      trackPointer(at: window.mouseLocationOutsideOfEventStream, flags: event.modifierFlags)
    }
    super.flagsChanged(with: event)
  }

  // MARK: - マウスの押下・ドラッグ・離し

  /// 変換中はまず IME へ渡す（IME が使わなければ、クリックの入口が変換を確定する）。面の並びの上の押下は、どこを押しても
  /// 並びの受け手へ利用者の操作として知らせる。俯瞰の上の押下は俯瞰が受ける
  /// （テキストの選択・ドラッグ＆ドロップは始まらない）。面の並びの見出し・絵だけの区画・境・つまみの上の押下は並びが受け、
  /// 離すまでの出来事も並びが受ける。区画の中身の面へは、面の座標の点で渡す。焦点を取らない所（→ `takesNoFocus(at:)`）の
  /// 押下は、窓からは焦点を取らない子 `FocuslessHitView` を経て届く。
  override func mouseDown(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    if composing, inputContext?.handleEvent(event) == true { return }
    if let place {
      let stack = place.stack
      stack.userDidInput()
      var used = false
      place.inputScope { used = stack.mouseDown(event, at: point) }
      if used {
        pointer.cancel()
        return
      }
    }
    guard let surface = place?.surface(at: point) else {
      pointer.cancel()
      return
    }
    if pointer.surface !== surface { pointer.cancel() }
    surface.userDidInput()
    pointer.surface = surface
    surface.input {
      if overview.mouseDown(at: point) { return }
      let target = surface.target(at: surface.local(point))
      place?.press(surface, target)
      pointer.mouseDown(event, in: self, target: target)
    }
  }

  override func mouseDragged(with event: NSEvent) {
    if composing, inputContext?.handleEvent(event) == true { return }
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
    surface.input {
      if overview.mouseUp(at: point) { return }
      pointer.mouseUp(event, in: self)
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
