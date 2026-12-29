import AppKit
import OrbeEditorCore
import QuartzCore
import simd

@MainActor
final class MouseSelection: NSObject {
  weak var surface: MetalTextSurface?
  weak var site: EditingSite?

  enum Drag {
    case text
    case numbers
    case link(MetalTextSurface.LinkHit, NSPoint)
    case candidate(Int, upstream: Bool, NSPoint)
    case zoneText
    case button(ZonePress)
    case leadingMark
    case foldBand(Int, Range<Int>)
    case gutterButton(Int, rowsVersion: Int)
    case numberSelect
  }

  struct ZonePress {
    var zone: ObjectIdentifier
    var id: AnyHashable
    var down: NSPoint
    var text: (AnyHashable, Int)?
  }

  var drag: Drag?
  private var others: [Cursor] = []
  private var moving: Cursor?
  private enum OptionPress {
    case adding([Cursor])
    case removed
  }

  private var optionPress: OptionPress?
  private var version: Int?
  var edge: Edge?
  var link: CADisplayLink?
  var lastFrame: CFTimeInterval?
  var point = CGPoint.zero
  weak var view: NSView?
  private static let clickSlop: CGFloat = 4

  func mouseDown(_ event: NSEvent, in view: NSView, target: SurfaceTarget) {
    guard let surface else { return }
    let control = event.modifierFlags.contains(.control)
    switch target {
    case .body, .zoneSpace:
      if !control { surface.setPrimary(.body) }
      mouseDown(event, in: view, site: surface.bodySite)
    case .field(let site):
      if !control, let field = site.field { surface.setPrimary(.field(field.id)) }
      mouseDown(event, in: view, site: site)
    case .zoneText, .leadingMark, .foldBand, .button, .gutterButton, .numberSelect:
      cancel()
      optionPress = nil
      guard !control else { return }
      let focuses: Bool =
        switch target {
        case .foldBand, .gutterButton, .numberSelect: false
        default: true
        }
      begin(event, in: view, focuses: focuses)
      press(target, event)
    case .rowBand, .gutterSpace:
      cancel()
      optionPress = nil
    }
  }

  private func begin(_ event: NSEvent, in view: NSView, focuses: Bool) {
    point = local(event.locationInWindow, in: view)
    self.view = view
    if focuses { view.window?.makeFirstResponder(view) }
  }

  private func mouseDown(_ event: NSEvent, in view: NSView, site: EditingSite) {
    cancel()
    let previous = optionPress
    optionPress = nil
    guard let surface else { return }
    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
    guard !flags.contains(.control) else { return }
    point = local(event.locationInWindow, in: view)
    guard let hit = site.hit(point), hit.area != .marks, hit.area != .overview,
      hit.area != .numbers || hit.onLine, let text = site.editingEnvironment()?.text
    else { return }
    site.markBodyInteracted()
    self.site = site
    self.view = view
    view.window?.makeFirstResponder(view)
    if hit.area == .text, flags.intersection([.command, .shift, .option]) == .command,
      event.clickCount == 1, let linkHit = surface.link(at: point)
    {
      drag = .link(linkHit, event.locationInWindow)
      return
    }
    let current = site.editor.state.cursors
    let primary = current.primary
    let shift = flags.contains(.shift)
    let adds =
      flags.contains(.option) && flags.isDisjoint(with: [.command, .shift])
      && (hit.area == .numbers || event.clickCount <= 3)
    let selection = primary.selection
    if site.isBody, hit.area == .text, event.clickCount == 1,
      flags.isDisjoint(with: [.shift, .command, .option]),
      selection.length > 0, hit.offset >= selection.location, hit.offset <= NSMaxRange(selection),
      site.character(at: point) != nil
    {
      drag = .candidate(hit.offset, upstream: hit.upstream, event.locationInWindow)
      return
    }
    version = site.currentContent?.version
    let clicks =
      event.clickCount == 2 && site.isBody && surface.isOnInsertedCharacter(point)
      ? 1 : event.clickCount
    let (cursor, reveal) = pressed(hit, clicks: clicks, shift: shift, from: primary, text)
    guard adds else { return press(others: [], moving: cursor, reveal: reveal) }
    if event.clickCount == 1 || hit.area == .numbers {
      if removeCursor(at: cursor.position, from: current) {
        optionPress = .removed
        return
      }
      optionPress = .adding(current.all)
      return press(others: current.all, moving: cursor, reveal: reveal)
    }
    optionPress = previous
    switch previous {
    case .adding(let base)?: press(others: base, moving: cursor, reveal: reveal)
    case .removed?: drag = nil
    case nil: press(others: [], moving: cursor, reveal: reveal)
    }
  }

  private func pressed(
    _ hit: PointerHit, clicks: Int, shift: Bool, from primary: Cursor, _ text: TextRope
  ) -> (Cursor, Reveal) {
    if hit.area == .numbers {
      drag = .numbers
      return (
        shift ? EditCommands.extendByLine(primary, toRow: hit.row, text) : Self.line(hit.row, text),
        .minimal
      )
    }
    drag = .text
    switch clicks {
    case ...1:
      return (
        shift ? Self.extend(primary, to: hit, text) : Cursor(hit.offset, upstream: hit.upstream),
        .minimal
      )
    case 2:
      return (
        shift
          ? EditCommands.extendByWord(primary, to: hit.offset, upstream: hit.upstream, text)
          : EditCommands.wordSelection(at: hit.offset, text), .minimal
      )
    case 3:
      return (
        shift
          ? EditCommands.extendByLine(primary, toRow: hit.row, text) : Self.line(hit.row, text),
        .minimal
      )
    default:
      drag = nil
      return (.selecting(NSRange(location: 0, length: text.length)), .none)
    }
  }

  private func removeCursor(at offset: Int, from cursors: CursorList) -> Bool {
    guard cursors.count > 1,
      let index = cursors.all.firstIndex(where: {
        $0.selection.location <= offset && offset <= NSMaxRange($0.selection)
      })
    else { return false }
    drag = nil
    var remaining = cursors.all
    remaining.remove(at: index)
    if let list = CursorList(remaining) { site?.editor.select(list, reveal: .none) }
    return true
  }

  private func press(others: [Cursor], moving: Cursor, reveal: Reveal) {
    self.others = others
    self.moving = moving
    place(reveal: reveal)
  }

  private func place(reveal: Reveal) {
    guard let site, let moving, let list = CursorList(others + [moving]) else { return }
    site.editor.select(
      list, reveal: reveal, of: NSRange(location: moving.position, length: 0),
      upstream: moving.upstream)
  }

  func mouseDragged(_ event: NSEvent, in view: NSView) {
    guard let drag, let surface else { return }
    switch drag {
    case .link, .foldBand, .gutterButton: return
    case .leadingMark, .numberSelect:
      return dragVertically(event, in: view)
    case .candidate(_, _, let down):
      guard Self.moved(event, from: down) > Self.clickSlop else { return }
      self.drag = nil
      surface.place?.view.beginTextDrag(from: surface, with: event)
      return
    case .button(let press):
      guard Self.moved(event, from: press.down) > Self.clickSlop, let (text, offset) = press.text,
        let entry = surface.zones[press.zone]
      else { return }
      self.drag = .zoneText
      surface.beginZoneSelection(entry, text: text, offset: offset, clicks: 1, extending: false)
      return dragVertically(event, in: view)
    case .zoneText:
      return dragVertically(event, in: view)
    case .text, .numbers:
      break
    }
    point = local(event.locationInWindow, in: view)
    let area = surface.surfaceLayout.text
    let column = area.minX
    if point.y < surface.topInset {
      autoscroll(.above(surface.topInset - point.y))
    } else if point.y > view.bounds.height {
      autoscroll(.below(point.y - view.bounds.height))
    } else if point.x < column || point.x > area.maxX, surface.rows.wrapping == nil {
      let lineEnd = point.x > area.maxX
      guard site?.isBody == true else {
        stopAutoscroll()
        return extend(to: point, lineEnd: lineEnd, reveal: .minimal)
      }
      autoscroll(lineEnd ? .right(point.x - area.maxX) : .left(column - point.x))
      extend(to: point, lineEnd: lineEnd, reveal: .none)
    } else {
      stopAutoscroll()
      extend(to: point, reveal: .minimal)
    }
  }

  var isAutoscrolling: Bool { link != nil }

  private func dragVertically(_ event: NSEvent, in view: NSView) {
    guard let surface else { return }
    point = local(event.locationInWindow, in: view)
    if point.y < surface.topInset {
      autoscroll(.above(surface.topInset - point.y))
    } else if point.y > view.bounds.height {
      autoscroll(.below(point.y - view.bounds.height))
    } else {
      stopAutoscroll()
      extendVerticalDrag(to: point)
    }
  }

  func mouseUp(_ event: NSEvent, in view: NSView) -> String? {
    stopAutoscroll()
    defer { drag = nil }
    if case .candidate(let offset, let upstream, _) = drag {
      site?.editor.select(CursorList(Cursor(offset, upstream: upstream)), reveal: .minimal)
      return nil
    }
    if releasePress(at: local(event.locationInWindow, in: view)) { return nil }
    guard case .link(let linkHit, let down) = drag, let surface else { return nil }
    guard Self.moved(event, from: down) <= Self.clickSlop,
      surface.link(at: local(event.locationInWindow, in: view)) == linkHit
    else { return nil }
    return linkHit.raw
  }

  private static func moved(_ event: NSEvent, from down: NSPoint) -> CGFloat {
    hypot(event.locationInWindow.x - down.x, event.locationInWindow.y - down.y)
  }

  func local(_ windowPoint: NSPoint, in view: NSView) -> CGPoint {
    let point = view.convert(windowPoint, from: nil)
    return surface?.local(point) ?? point
  }

  func cancel() {
    stopAutoscroll()
    if case .leadingMark = drag { surface?.releaseLeadingMark() }
    if case .numberSelect = drag { surface?.releaseNumberSelect() }
    drag = nil
    others = []
    moving = nil
  }

  static func line(_ row: Int, _ text: TextRope) -> Cursor {
    let range = NSRange(
      location: text.lineStart(row), length: text.lineEnd(row) - text.lineStart(row))
    return Cursor(selectionStart: range, unit: .line, position: NSMaxRange(range))
  }

  private static func extend(_ cursor: Cursor, to hit: PointerHit, _ text: TextRope) -> Cursor {
    switch cursor.unit {
    case .character: return cursor.moved(to: hit.offset, extending: true, upstream: hit.upstream)
    case .word:
      return EditCommands.extendByWord(cursor, to: hit.offset, upstream: hit.upstream, text)
    case .line: return EditCommands.extendByLine(cursor, toRow: hit.row, text)
    }
  }

  func extend(
    to point: CGPoint, position: SIMD2<Double>? = nil, lineEnd: Bool? = nil, reveal: Reveal
  ) {
    guard let site, let drag, let moving, let content = site.currentContent,
      var hit = site.hit(point, position: position)
    else { return }
    guard content.version == version else { return cancel() }
    let text = content.text
    if let lineEnd { hit = Self.edge(of: hit, lineEnd: lineEnd, text, site.surface.rows) }
    if case .numbers = drag {
      self.moving = EditCommands.extendByLine(moving, toRow: hit.row, text)
    } else {
      self.moving = Self.extend(moving, to: hit, text)
    }
    place(reveal: reveal)
  }
}
