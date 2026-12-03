import AppKit
import OrbeEditorCore

/// 点の下の並びのもの。見出し（上端に留まっているものを含む）・つまみ・境の当たりが、区画の中身より先に当たる。
enum StackHit {
  case surface(MetalTextSurface)
  /// 区画 `index` の見出しか絵だけの区画の絵と、絵の中の点。
  case header(Int, CGPoint)
  case picture(Int, CGPoint)
  case divider
  case thumb
  /// 空き・見出しだけの区画の下・区画の無い所。
  case none
}

/// 見出しか絵だけの区画の押せる場所（絵と id で引く）。
struct StackButton: Equatable {
  let zone: ObjectIdentifier
  let id: AnyHashable
}

/// 押している並びのもの——押せる場所、境（押した点から左の面の右端までの距離を保って引く）、つまみ（押したときの位置と
/// 点の y から引く）。
enum StackPress {
  case button(StackButton)
  case divider(grab: CGFloat)
  case thumb(ScrollbarGeometry, y: CGFloat)
  /// 何も受けない所（離すまで何もしない）。
  case idle

  var isThumb: Bool {
    if case .thumb = self { return true }
    return false
  }

  var isDivider: Bool {
    if case .divider = self { return true }
    return false
  }
}

/// 並びの当たり——押す・引く・離す・ホバー・ポインタの形。区画の中身の面への出来事は、面が受ける（→ `MetalTextView`）。
extension MetalSurfaceStack {
  /// 縦のつまみ（スクロールできなければ nil）。位置は描画スレッドが描いた位置と同じ式で出す（→ `StackThumb`）。
  func thumb() -> (geometry: ScrollbarGeometry, rect: CGRect)? {
    let shown = place.scroll.peek(at: CACurrentMediaTime())
    return StackThumb.make(
      size: size, width: CGFloat(style.overview.scrollbar.width), position: shown.position.y,
      maximum: shown.limits.maximum.y)
  }

  /// 点（並びの view の座標）の下のもの。最後の区画の中身は並びの下端まで。
  func hit(at point: CGPoint) -> StackHit {
    guard !sections.isEmpty else { return .none }
    if let thumb = thumb(), thumb.rect.contains(point) { return .thumb }
    let position = place.scroll.peek(at: CACurrentMediaTime()).position.y
    let geometry = geometry
    let y = Double(point.y) + position
    let index = min(geometry.sections(from: y, to: y).lowerBound, sections.count - 1)
    let section = sections[index]
    let top = geometry.tops[index] - position
    let header = section.header?.height ?? 0
    if section.header != nil {
      let bottom = index == sections.count - 1 ? .infinity : geometry.tops[index + 1] - position
      let headerTop = min(max(top, 0), bottom - header)
      if Double(point.y) >= headerTop, Double(point.y) < headerTop + header {
        return .header(index, CGPoint(x: point.x, y: point.y - CGFloat(headerTop)))
      }
    }
    switch section.body {
    case .picture:
      return .picture(index, CGPoint(x: point.x, y: point.y - CGFloat(top + header)))
    case .surface(let surface):
      return .surface(surface)
    case .pair(let left, let right):
      let split = split
      if abs(point.x - split.center) <= split.reach(hitWidth: layout.divider.hitWidth) {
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
  private func entry(of hit: StackHit) -> (ZoneEntry, CGPoint)? {
    switch hit {
    case .header(let index, let point):
      return headers[sections[index].id].map { ($0, point) }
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

  /// 押した。点の下が並びのもの（区画の中身の面でないもの）なら受けて true——押せる場所は押下を覚え、境はダブルクリックを
  /// 知らせるか引き始め、つまみは引き始める。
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
    case .thumb:
      guard let thumb = thumb() else { return true }
      press = .thumb(thumb.geometry, y: point.y)
      invalidate()
    case .header, .picture, .none:
      if let (entry, button) = button(at: point) {
        press = .button(StackButton(zone: ObjectIdentifier(entry.zone), id: button.id))
      } else {
        press = .idle
      }
    }
    return true
  }

  /// 引いた。並びのものを押していれば受けて true——境は左の面の幅を、つまみは並びの位置を、点から出す。
  func mouseDragged(to point: CGPoint) -> Bool {
    guard let press else { return false }
    switch press {
    case .divider(let grab):
      delegate?.stack(self, didDragDividerToLeft: point.x - grab)
    case .thumb(let geometry, let y):
      pendingPosition = SIMD2(
        shownPosition.x, Double(geometry.position(afterDragging: point.y - y)))
      place.flushLater()
    case .button, .idle:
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
    case .idle:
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
    input.drag = press?.isThumb == true ? .vertical : nil
    input.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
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

  /// 点の下が並びのものなら、そのポインタの形（押せる場所は載せる側が決めた形、境は左右の矢印、ほかは矢印）。区画の中身の
  /// 面の上なら nil。
  func cursor(at point: CGPoint) -> NSCursor? {
    switch hit(at: point) {
    case .surface: return nil
    case .divider: return .resizeLeftRight
    case .thumb, .none: return .arrow
    case .header, .picture: return button(at: point)?.1.cursor ?? .arrow
    }
  }
}

/// 並びの縦のつまみ——右端に、スクロールバーの幅で、並びの見えている高さに対する比例で置く。
enum StackThumb {
  /// 大きさ `size` の並びの、幅 `width` のつまみ（スクロールできなければ nil）。`position` は並びの位置、`maximum` は位置の
  /// 上限。
  static func make(size: CGSize, width: CGFloat, position: Double, maximum: Double) -> (
    geometry: ScrollbarGeometry, rect: CGRect
  )? {
    let height = size.height
    guard maximum > 0, height > 0, width > 0 else { return nil }
    let geometry = ScrollbarGeometry(
      visible: height, total: CGFloat(maximum) + height,
      position: CGFloat(min(max(0, position), maximum)), trackLength: height)
    guard geometry.isNeeded else { return nil }
    return (
      geometry,
      CGRect(
        x: size.width - width, y: geometry.sliderPosition, width: width,
        height: geometry.sliderLength)
    )
  }
}
