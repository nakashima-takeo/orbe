import AppKit
import OrbeEditorCore

extension MetalSurfaceStack {
  func thumb(_ axis: StackThumb.Axis) -> (geometry: ScrollbarGeometry, rect: CGRect)? {
    guard overview == .thumbs else { return nil }
    return thumb(axis, in: currentShown())
  }

  private func thumb(_ axis: StackThumb.Axis, in shown: StackShown) -> (
    geometry: ScrollbarGeometry, rect: CGRect
  )? {
    guard overview == .thumbs else { return nil }
    let scrollbar = style.overview.scrollbar
    return StackThumb.make(
      axis, size: size, thickness: (scrollbar.width, scrollbar.horizontalHeight),
      position: shown.position, maximum: shown.scrollLimits.maximum)
  }

  func hit(at point: CGPoint) -> StackHit {
    guard !sections.isEmpty else { return .none }
    let shown = currentShown()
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

  func computeDividerHighlighted() -> Bool {
    if press?.isDivider == true { return true }
    guard let pointer else { return false }
    if case .divider = hit(at: pointer) { return true }
    return false
  }

  private func updateDividerHighlight() {
    let next = computeDividerHighlighted()
    guard next != dividerHighlighted else { return }
    dividerHighlighted = next
    invalidate()
  }

  func surface(at point: CGPoint) -> MetalTextSurface? { hit(at: point).surface }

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

  func button(for hit: StackHit) -> (ZoneEntry, ZoneHits.Button)? {
    guard let (entry, local) = entry(of: hit), let button = entry.hits.button(at: local)
    else { return nil }
    return (entry, button)
  }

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

  private static let clickSlop: CGFloat = 4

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

  func cancelPress() {
    press = nil
    hover(at: nil)
    invalidate()
  }

  func cancelPress(for surface: MetalTextSurface) {
    switch press {
    case .pairFold(let left, _, _) where left === surface,
      .pairGutterButton(let left, _, _) where left === surface:
      press = nil
    default:
      break
    }
  }

  var thumbInput: OverviewInput {
    var input = OverviewInput()
    input.hovering = pointer != nil
    input.pointer = pointer
    input.drag = press?.thumbAxis?.drag
    return input
  }

  var hasInteractivePointerTargets: Bool {
    hoveredButton != nil || dividerHighlighted
      || (pointer != nil && (!headers.isEmpty || !pictureIndices.isEmpty))
  }

  @discardableResult
  func hover(at point: CGPoint?) -> MetalTextSurface? {
    hover(at: point, hit: point.map(hit(at:)))
  }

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
        : currentHit.flatMap(button(for:)).map { StackButton(zone: $0.0.zone, id: $0.1.id) }
      guard next != hoveredButton else { return }
      let previous = hoveredButton
      hoveredButton = next
      if let previous { previous.zone.zone(.exited(previous.id)) }
      if let next { next.zone.zone(.entered(next.id)) }
    }
    return stackHovered
  }

  func cursor(at point: CGPoint) -> NSCursor? { cursor(for: hit(at: point)) }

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
