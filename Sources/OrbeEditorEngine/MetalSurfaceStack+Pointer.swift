import AppKit
import OrbeEditorCore

/// 並びの当たり——押す・引く・離す・ホバー・ポインタの形。区画の中身の面への出来事は、面が受ける（→ `MetalTextView`）。
extension MetalSurfaceStack {
  /// 向き `axis` のつまみ（→ `thumb(_:in:)`。今の見せ方で）。
  func thumb(_ axis: StackThumb.Axis) -> (geometry: ScrollbarGeometry, rect: CGRect)? {
    guard overview == .thumbs else { return nil }
    return thumb(axis, in: shown(at: CACurrentMediaTime()))
  }

  /// 見せ方 `shown` での、向き `axis` のつまみ（その向きにスクロールできないか、文書の形なら nil）。位置は描画スレッドが
  /// 描いた位置と同じ式で出す（→ `StackThumb`）。
  private func thumb(_ axis: StackThumb.Axis, in shown: StackShown) -> (
    geometry: ScrollbarGeometry, rect: CGRect
  )? {
    guard overview == .thumbs else { return nil }
    let scrollbar = style.overview.scrollbar
    return StackThumb.make(
      axis, size: size, thickness: (scrollbar.width, scrollbar.horizontalHeight),
      position: shown.position, maximum: shown.scrollLimits.maximum)
  }

  /// 点（並びの view の座標）の下のもの。つまみ・見出しと中身の置き方は、今の見せ方 1 つから描画スレッドと同じ式
  /// （→ `StackGeometry.placement`）で出す。最後の区画の中身は並びの下端まで。
  func hit(at point: CGPoint) -> StackHit {
    guard !sections.isEmpty else { return .none }
    let shown = shown(at: CACurrentMediaTime())
    for axis in StackThumb.Axis.allCases where thumb(axis, in: shown)?.rect.contains(point) == true
    {
      return .thumb(axis)
    }
    let position = shown.position.y
    let geometry = geometry
    let y = Double(point.y) + position
    let index = min(geometry.sections(from: y, to: y).lowerBound, sections.count - 1)
    let section = sections[index]
    let band = section.band
    let placed = geometry.placement(of: index, header: band, position: position)
    if section.header != nil, placed.hitsHeader(Double(point.y), header: band) {
      return .header(index, CGPoint(x: point.x, y: point.y - CGFloat(placed.headerTop)))
    }
    switch section.body {
    case .picture:
      return .picture(index, CGPoint(x: point.x, y: point.y - CGFloat(placed.top + band)))
    case .surface(let surface):
      return .surface(surface)
    case .pair(let left, let right):
      let split = split
      if Double(point.y) >= placed.bodyTop {
        let onDivider =
          layout.divider.style == .gutter
          ? (point.x >= split.left && point.x < split.right)
          : (abs(point.x - split.center) <= split.reach(hitWidth: layout.divider.hitWidth))
        if onDivider {
          return hitPairDivider(
            at: point, left: left, sectionTop: placed.top, band: band, split: split)
        }
      }
      return point.x < split.center ? .surface(left) : .surface(right)
    case .none, .space:
      return .none
    }
  }

  /// 並列区画の境（`.line` / `.gutter`）上の当たり。優先順: 畳み帯 → 飾り帯（`.gutter` のみ非インタラクティブ）→
  /// 操作ガターボタン（`.gutter` のみ）→ リサイズ境。
  private func hitPairDivider(
    at point: CGPoint, left: MetalTextSurface, sectionTop: Double, band: Double, split: StackSplit
  ) -> StackHit {
    let contentY = Double(point.y) - (sectionTop + band)
    let item = left.rows.item(atY: contentY)
    if case .band(let index) = item, left.rows.hasBand(index) {
      return .pairFold(left, index)
    }
    if layout.divider.style == .gutter {
      if case .block(let index) = item, case .rowBand = left.rows.contents[index] {
        return .pairRowBand
      }
      if let id = left.gutterButton(atGutterX: point.x - split.left, contentY: contentY) {
        return .pairGutterButton(left, id)
      }
    }
    return .divider
  }

  /// 境を強調表示するか（ドラッグ中、またはポインタが `.divider` 当たり上にある間）。
  func computeDividerHighlighted() -> Bool {
    if press?.isDivider == true { return true }
    guard let pointer else { return false }
    if case .divider = hit(at: pointer) { return true }
    return false
  }

  /// 境の強調状態を更新し、変化があれば再描画を予約する。
  private func updateDividerHighlight() {
    let next = computeDividerHighlighted()
    guard next != dividerHighlighted else { return }
    dividerHighlighted = next
    invalidate()
  }

  /// 点の下の区画の面（区画の中身が面でなければ nil）。
  func surface(at point: CGPoint) -> MetalTextSurface? { hit(at: point).surface }

  /// 区画 `index` の見出しか絵だけの区画の絵（見出しは描いているときだけ）。
  func entry(of hit: StackHit) -> (ZoneEntry, CGPoint)? {
    switch hit {
    case .header(let index, let point):
      return headers[index].map { ($0, point) }
    case .picture(let index, let point):
      guard case .picture(let entry) = sections[index].body else { return nil }
      return (entry, point)
    case .surface, .pairFold, .pairGutterButton, .pairRowBand, .divider, .thumb, .none:
      return nil
    }
  }

  /// 当たり `hit` の押せる場所。
  private func button(for hit: StackHit) -> (ZoneEntry, ZoneHits.Button)? {
    guard let (entry, local) = entry(of: hit), let button = entry.hits.button(at: local)
    else { return nil }
    return (entry, button)
  }

  /// 並びが描いている絵 `zone` の押せる場所 `id` の、並びの view 座標での矩形（描いていなければ nil）。
  func buttonFrame(of id: AnyHashable, in zone: SurfaceZone) -> CGRect? {
    guard let index = indexByZone[ObjectIdentifier(zone)] else { return nil }
    let section = sections[index]
    let placed = geometry.placement(of: index, header: section.band, position: shownPosition.y)
    let entry: ZoneEntry
    let originY: CGFloat
    if let header = section.header, header.zone === zone, let drawn = headers[index] {
      entry = drawn
      originY = CGFloat(placed.headerTop)
    } else if case .picture(let drawn) = section.body, drawn.zone === zone {
      entry = drawn
      originY = CGFloat(placed.top + section.band)
    } else {
      return nil
    }
    guard let frame = entry.hits.buttonFrame(of: id) else { return nil }
    return frame.offsetBy(dx: 0, dy: originY)
  }

  // MARK: - 押す・引く・離す

  /// 押してからこれ以上動けば、選べる文に重なる押せる場所から選択へ切り替える（`MouseSelection` と同じ 4pt）。
  private static let clickSlop: CGFloat = 4

  /// 押した。点の下が並びのもの（区画の中身の面でないもの）なら受けて true——押せる場所は押下を覚え、絵の選べる文は
  /// 押した回数と ⇧ で選び始め、余白は既に選択があれば解き、境はダブルクリックを知らせるか引き始め、つまみは引き始める。
  /// ⌃ の押下は右クリックのメニューに任せる。
  func mouseDown(_ event: NSEvent, at point: CGPoint) -> Bool {
    let hit = hit(at: point)
    switch hit {
    case .surface:
      return false
    case .pairFold(let left, let index):
      press =
        event.modifierFlags.contains(.control)
        ? .idle : .pairFold(left, index, left.rows.fold(index))
    case .pairGutterButton(let left, let id):
      press =
        event.modifierFlags.contains(.control)
        ? .idle : .pairGutterButton(left, id, rowsVersion: left.rows.version)
    case .pairRowBand:
      press = .idle
    case .divider:
      if event.clickCount == 2 {
        press = .idle
        delegate?.stackDidDoubleClickDivider(self)
      } else {
        press = .divider(grab: point.x - split.left)
        updateDividerHighlight()
        invalidate()
      }
    case .thumb(let axis):
      stopGlide()
      guard let thumb = thumb(axis) else { return true }
      press = .thumb(axis, thumb.geometry, from: axis.coordinate(of: point))
      invalidate()
    case .header, .picture, .none:
      guard !event.modifierFlags.contains(.control) else {
        press = .idle
        return true
      }
      if let (entry, local) = self.entry(of: hit), let button = entry.hits.button(at: local) {
        press = .button(
          StackButtonPress(
            zone: ObjectIdentifier(entry.zone), id: button.id, down: point,
            text: entry.hits.text(at: local)))
      } else if let found = text(at: point) {
        press = .text
        beginTextSelection(
          found.entry, text: found.spot.text, offset: found.spot.offset, clicks: event.clickCount,
          extending: event.modifierFlags.contains(.shift))
      } else {
        if textSelection != nil { place.returnPrimaryToKeySurface() }
        press = .idle
      }
    }
    return true
  }

  /// 引いた。並びのものを押していれば受けて true——選べる文に重なる押せる場所は 4pt を越えて動けば選択へ切り替え、
  /// 絵の選べる文は選択を点まで伸ばし、境は左の面の幅を、つまみは並びのその向きの位置を、点から出す。
  func mouseDragged(to point: CGPoint) -> Bool {
    guard let press else { return false }
    switch press {
    case .divider(let grab):
      pointer = CGRect(origin: .zero, size: size).contains(point) ? point : nil
      delegate?.stack(self, didDragDividerToLeft: point.x - grab)
    case .thumb(let axis, let geometry, let from):
      var position = shownPosition
      let dragged = Double(geometry.position(afterDragging: axis.coordinate(of: point) - from))
      switch axis {
      case .vertical: position.y = dragged
      case .horizontal: position.x = dragged
      }
      placePosition(position)
    case .button(let pressed):
      guard hypot(point.x - pressed.down.x, point.y - pressed.down.y) > Self.clickSlop,
        let (text, offset) = pressed.text, let entry = drawnEntry(of: pressed.zone)
      else { break }
      self.press = .text
      place.viewIfLoaded?.window?.makeFirstResponder(place.viewIfLoaded)
      beginTextSelection(entry, text: text, offset: offset, clicks: 1, extending: false)
      extendTextSelection(to: point)
    case .text:
      extendTextSelection(to: point)
    case .pairFold, .pairGutterButton, .idle:
      break
    }
    return true
  }

  /// 離した。並びのものを押していれば受けて true——押せる場所は、同じ押せる場所の上で離したときだけ載せる側へ知らせる。
  func mouseUp(at point: CGPoint) -> Bool {
    guard let press else { return false }
    self.press = nil
    switch press {
    case .button(let pressed):
      if let (entry, button) = button(for: hit(at: point)),
        ObjectIdentifier(entry.zone) == pressed.zone,
        button.id == pressed.id
      {
        entry.zone.zone(.pressed(pressed.id))
      }
    case .pairFold(let left, let index, let lines):
      if !left.isClosed, case .pairFold(let upLeft, let upIndex) = hit(at: point), upLeft === left,
        upIndex == index, left.rows.fold(index) == lines
      {
        left.pressFoldBand(index)
      }
      place.markPointerDirty()
    case .pairGutterButton(let left, let id, let rowsVersion):
      if !left.isClosed, case .pairGutterButton(let upLeft, let upID) = hit(at: point),
        upLeft === left, upID == id, left.rows.version == rowsVersion
      {
        left.pressGutterButton(id)
      }
      place.markPointerDirty()
    case .thumb:
      invalidate()
    case .divider:
      pointer = CGRect(origin: .zero, size: size).contains(point) ? point : nil
      updateDividerHighlight()
      invalidate()
      place.markPointerDirty()
    case .text, .idle:
      break
    }
    return true
  }

  /// 押している間に窓から外れた（mouse-up が届かない）。ポインタとホバーも外す。
  func cancelPress() {
    press = nil
    hover(at: nil)
    invalidate()
  }

  /// 面 `surface` が外れた・閉じられたときに、その面を参照する並列中央の押下を解除する。
  func cancelPress(for surface: MetalTextSurface) {
    switch press {
    case .pairFold(let left, _, _) where left === surface,
      .pairGutterButton(let left, _, _) where left === surface:
      press = nil
    default:
      break
    }
  }

  /// つまみの操作の状態（描画スレッドが、つまみの濃さと色を決める）。
  var thumbInput: OverviewInput {
    var input = OverviewInput()
    input.hovering = pointer != nil
    input.pointer = pointer
    input.drag = press?.thumbAxis?.drag
    return input
  }

  // MARK: - ホバーとポインタの形

  /// ポインタの下で当たりかホバーの状態が位置とともに変わりうるもの（見出し・絵だけの区画）があってポインタが並びの上に
  /// あるか、ホバー中の押せる場所か境の強調があるか。
  var hasInteractivePointerTargets: Bool {
    hoveredButton != nil || dividerHighlighted
      || (pointer != nil && (!headers.isEmpty || !pictureIndices.isEmpty))
  }

  /// ポインタ（並びの view の座標。外なら nil）の下へ、見出しと絵だけの区画の押せる場所・境の強調・並列中央の畳み帯と
  /// 操作ガターボタンのホバーを移す（→ `hover(at:hit:)`）。
  @discardableResult
  func hover(at point: CGPoint?) -> MetalTextSurface? {
    hover(at: point, hit: point.map(hit(at:)))
  }

  /// ポインタ `point` とその下の当たり `hit` へホバーを移す。並列中央のホバーを左面へ直接適用したときは、その左面を返す。
  /// 移す間に起きた確定はポインタを引き直さない（今のポインタで引いている最中なので。→ `SurfacePlace.pointerScope`）。
  @discardableResult
  func hover(at point: CGPoint?, hit currentHit: StackHit?) -> MetalTextSurface? {
    var stackHovered: MetalTextSurface?
    place.pointerScope {
      if point != pointer {
        pointer = point
        invalidate()
      }
      let dividing = press?.isDivider == true
      let dividerHit = if case .divider = currentHit { true } else { false }
      let nextHighlight = dividing || dividerHit
      if nextHighlight != dividerHighlighted {
        dividerHighlighted = nextHighlight
        invalidate()
      }
      if !dividing {
        switch currentHit {
        case .pairFold(let left, let index):
          left.hoverFromPairDivider(fold: index, gutterButton: nil)
          stackHovered = left
        case .pairGutterButton(let left, let id):
          left.hoverFromPairDivider(fold: nil, gutterButton: id)
          stackHovered = left
        default:
          break
        }
      }
      let next =
        dividing
        ? nil
        : currentHit.flatMap(button(for:)).map {
          StackButton(zone: ObjectIdentifier($0.0.zone), id: $0.1.id)
        }
      guard next != hoveredButton else { return }
      let previous = hoveredButton
      hoveredButton = next
      if let previous, let index = indexByZone[previous.zone] {
        zone(previous.zone, at: index)?.zone(.exited(previous.id))
      }
      if let next, let index = indexByZone[next.zone] {
        zone(next.zone, at: index)?.zone(.entered(next.id))
      }
    }
    return stackHovered
  }

  private func zone(_ id: ObjectIdentifier, at index: Int) -> SurfaceZone? {
    let section = sections[index]
    if let header = section.header, ObjectIdentifier(header.zone) == id { return header.zone }
    if case .picture(let entry) = section.body, ObjectIdentifier(entry.zone) == id {
      return entry.zone
    }
    return nil
  }

  /// 点の下が並びのものなら、そのポインタの形（→ `cursor(for:)`）。
  func cursor(at point: CGPoint) -> NSCursor? { cursor(for: hit(at: point)) }

  /// 当たり `hit` が並びのものなら、そのポインタの形（押せる場所は載せる側が決めた形、絵の選べる文は I ビーム、境は左右の
  /// 矢印、並列中央の畳み帯・ガターボタンは指、ほかは矢印）。区画の中身の面の上なら nil。
  func cursor(for hit: StackHit) -> NSCursor? {
    if press?.isDivider == true { return .resizeLeftRight }
    switch hit {
    case .surface: return nil
    case .pairFold, .pairGutterButton: return .pointingHand
    case .divider: return .resizeLeftRight
    case .pairRowBand, .thumb, .none: return .arrow
    case .header, .picture:
      return button(for: hit)?.1.cursor ?? (text(for: hit) != nil ? .iBeam : .arrow)
    }
  }
}
