import AppKit
import OrbeEditorCore

/// 点の下の並びのもの。見出し（上端に留まっているものを含む）・つまみ・境の当たりが、区画の中身より先に当たる。
enum StackHit {
  case surface(MetalTextSurface)
  /// 区画 `index` の見出しか絵だけの区画の絵と、絵の中の点。
  case header(Int, CGPoint)
  case picture(Int, CGPoint)
  case divider
  case thumb(StackThumb.Axis)
  /// 空き・見出しだけの区画の下・区画の無い所。
  case none
}

/// 見出しか絵だけの区画の押せる場所（絵と id で引く）。
struct StackButton: Equatable {
  let zone: ObjectIdentifier
  let id: AnyHashable
}

/// 押している押せる場所——絵・id・押した位置（並びの view の座標）と、重なる選べる文（まとまりと位置）。
struct StackButtonPress {
  let zone: ObjectIdentifier
  let id: AnyHashable
  let down: CGPoint
  let text: (AnyHashable, Int)?
}

/// 押している並びのもの——押せる場所（選べる文に重なれば 4pt を越えてドラッグしたときに選択へ切り替わる）、絵の選べる文
/// （引けば選択を伸ばす）、境（押した点から左の面の右端までの距離を保って引く）、つまみ（押したときの位置と点のその向きの
/// 座標 `from` から引く）。
enum StackPress {
  case button(StackButtonPress)
  case text
  case divider(grab: CGFloat)
  case thumb(StackThumb.Axis, ScrollbarGeometry, from: CGFloat)
  /// 何も受けない所（離すまで何もしない）。
  case idle

  /// 引いているつまみの向き。
  var thumbAxis: StackThumb.Axis? {
    if case .thumb(let axis, _, _) = self { return axis }
    return nil
  }

  var isDivider: Bool {
    if case .divider = self { return true }
    return false
  }
}

/// 並びの当たり——押す・引く・離す・ホバー・ポインタの形。区画の中身の面への出来事は、面が受ける（→ `MetalTextView`）。
extension MetalSurfaceStack {
  /// 向き `axis` のつまみ（その向きにスクロールできないか、文書の形なら nil）。位置は描画スレッドが描いた位置と同じ式で
  /// 出す（→ `StackThumb`）。
  func thumb(_ axis: StackThumb.Axis) -> (geometry: ScrollbarGeometry, rect: CGRect)? {
    guard overview == .thumbs else { return nil }
    let shown = place.scroll.peek(at: CACurrentMediaTime())
    let scrollbar = style.overview.scrollbar
    return StackThumb.make(
      axis, size: size, thickness: (scrollbar.width, scrollbar.horizontalHeight),
      position: shown.position, maximum: shown.limits.maximum)
  }

  /// 点（並びの view の座標）の下のもの。見出しと中身の置き方は描画スレッドと同じ式（→ `StackGeometry.placement`）で出す。
  /// 最後の区画の中身は並びの下端まで。
  func hit(at point: CGPoint) -> StackHit {
    guard !sections.isEmpty else { return .none }
    for axis in StackThumb.Axis.allCases where thumb(axis)?.rect.contains(point) == true {
      return .thumb(axis)
    }
    let position = place.scroll.peek(at: CACurrentMediaTime()).position.y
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
      if Double(point.y) >= placed.bodyTop,
        abs(point.x - split.center) <= split.reach(hitWidth: layout.divider.hitWidth)
      {
        return .divider
      }
      return point.x < split.center ? .surface(left) : .surface(right)
    case .none, .space:
      return .none
    }
  }

  /// 点の下の区画の面（区画の中身が面でなければ nil）。
  func surface(at point: CGPoint) -> MetalTextSurface? {
    if case .surface(let surface) = hit(at: point) { return surface }
    return nil
  }

  /// 区画 `index` の見出しか絵だけの区画の絵（見出しは描いているときだけ）。
  func entry(of hit: StackHit) -> (ZoneEntry, CGPoint)? {
    switch hit {
    case .header(let index, let point):
      return headers[index].map { ($0, point) }
    case .picture(let index, let point):
      guard case .picture(let entry) = sections[index].body else { return nil }
      return (entry, point)
    case .surface, .divider, .thumb, .none:
      return nil
    }
  }

  /// 点の下の押せる場所。
  private func button(at point: CGPoint) -> (ZoneEntry, ZoneHits.Button)? {
    guard let (entry, local) = entry(of: hit(at: point)), let button = entry.hits.button(at: local)
    else { return nil }
    return (entry, button)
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
    case .divider:
      if event.clickCount == 2 {
        press = .idle
        delegate?.stackDidDoubleClickDivider(self)
      } else {
        press = .divider(grab: point.x - split.left)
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
    case .idle:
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
      if let (entry, button) = button(at: point), ObjectIdentifier(entry.zone) == pressed.zone,
        button.id == pressed.id
      {
        entry.zone.zone(.pressed(pressed.id))
      }
    case .thumb, .divider:
      invalidate()
    case .text, .idle:
      break
    }
    return true
  }

  /// 押している間に窓から外れた（mouse-up が届かない）。
  func cancelPress() {
    press = nil
    pointer = nil
    invalidate()
  }

  /// つまみの操作の状態（描画スレッドが、つまみの濃さと色を決める）。
  var thumbInput: OverviewInput {
    var input = OverviewInput()
    input.hovering = pointer != nil
    input.pointer = pointer
    input.drag = press?.thumbAxis?.drag
    input.reduceMotion = place.reduceMotion
    return input
  }

  // MARK: - ホバーとポインタの形

  /// ポインタ（並びの view の座標。外なら nil）の下へ、見出しと絵だけの区画の押せる場所のホバーを移し、出入りを載せる側へ
  /// 知らせる。つまみの操作の状態へポインタの位置を書く。
  func hover(at point: CGPoint?) {
    if point != pointer {
      pointer = point
      invalidate()
    }
    let next = point.flatMap(button(at:)).map {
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

  private func zone(_ id: ObjectIdentifier, at index: Int) -> SurfaceZone? {
    let section = sections[index]
    if let header = section.header, ObjectIdentifier(header.zone) == id { return header.zone }
    if case .picture(let entry) = section.body, ObjectIdentifier(entry.zone) == id {
      return entry.zone
    }
    return nil
  }

  /// 点の下が並びのものなら、そのポインタの形（押せる場所は載せる側が決めた形、絵の選べる文は I ビーム、境は左右の矢印、
  /// ほかは矢印）。区画の中身の面の上なら nil。
  func cursor(at point: CGPoint) -> NSCursor? {
    switch hit(at: point) {
    case .surface: return nil
    case .divider: return .resizeLeftRight
    case .thumb, .none: return .arrow
    case .header, .picture:
      return button(at: point)?.1.cursor ?? (text(at: point) != nil ? .iBeam : .arrow)
    }
  }
}

/// 並びのつまみ——縦は右端に縦のスクロールバーの幅で、横は下端に横のスクロールバーの高さで（右端の縦のつまみの列を除いた
/// 幅を動く）、並びの見えている大きさに対する比例で置く。横は、横に送る面（折り返さない面）の行が並びの幅を超えるときだけ
/// 出る。
enum StackThumb {
  enum Axis: CaseIterable {
    case vertical, horizontal

    /// この向きのつまみを引いている操作の状態。
    var drag: OverviewInput.Drag {
      switch self {
      case .vertical: .vertical
      case .horizontal: .horizontal
      }
    }

    /// 点のこの向きの座標。
    func coordinate(of point: CGPoint) -> CGFloat {
      switch self {
      case .vertical: point.y
      case .horizontal: point.x
      }
    }
  }

  /// 大きさ `size` の並びの、向き `axis` のつまみ（その向きにスクロールできなければ nil）。`thickness` は縦のつまみの幅と
  /// 横のつまみの高さ、`position` は並びの位置、`maximum` は位置の上限。
  static func make(
    _ axis: Axis, size: CGSize, thickness: (vertical: CGFloat, horizontal: CGFloat),
    position: SIMD2<Double>, maximum: SIMD2<Double>
  ) -> (geometry: ScrollbarGeometry, rect: CGRect)? {
    let (visible, track, limit, at, across) =
      switch axis {
      case .vertical:
        (size.height, size.height, maximum.y, position.y, thickness.vertical)
      case .horizontal:
        (size.width, size.width - thickness.vertical, maximum.x, position.x, thickness.horizontal)
      }
    guard limit > 0, visible > 0, track > 0, across > 0 else { return nil }
    let geometry = ScrollbarGeometry(
      visible: visible, total: CGFloat(limit) + visible,
      position: CGFloat(min(max(0, at), limit)), trackLength: track)
    guard geometry.isNeeded else { return nil }
    let rect =
      switch axis {
      case .vertical:
        CGRect(
          x: size.width - across, y: geometry.sliderPosition, width: across,
          height: geometry.sliderLength)
      case .horizontal:
        CGRect(
          x: geometry.sliderPosition, y: size.height - across, width: geometry.sliderLength,
          height: across)
      }
    return (geometry, rect)
  }
}
