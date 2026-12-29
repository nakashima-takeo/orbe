import AppKit
import OrbeEditorCore

struct LeadingMarkMaterial: Sendable {
  var look: ZoneMaterial?
  var size: CGSize
  var hover: LeadingMarkRow?
  var range: (first: LeadingMarkRow, last: LeadingMarkRow)?
}

struct LeadingMarkDrag {
  var anchor: LeadingMarkSpot
  var end: LeadingMarkSpot
  var version: Int?

  func ordered(in rows: RowLayout) -> (first: LeadingMarkSpot, last: LeadingMarkSpot) {
    rows.precedes(end.row, anchor.row) ? (end, anchor) : (anchor, end)
  }
}

extension MetalTextSurface {
  var showsLeadingMarks: Bool { presentation.leadingMark != nil && rows.hasLeadingMarks }

  func leadingMarkSpot(at point: CGPoint) -> LeadingMarkSpot? {
    guard showsLeadingMarks, let text = currentContent?.text,
      overviewArea(at: point) == nil, point.x < surfaceLayout.text.maxX,
      point.y >= topInset
    else { return nil }
    let y = Double(point.y - topInset) + scrollPosition.y
    return rows.markSpot(atY: y, lineCount: text.lineCount)
  }

  func leadingMarkTarget(at point: CGPoint) -> LeadingMarkSpot? {
    let gutter = surfaceLayout.gutter
    guard point.x >= gutter.action, point.x < gutter.numbersStart else { return nil }
    return leadingMarkSpot(at: point)
  }

  func hoverLeadingMark(at point: CGPoint?) {
    if leadingMarkHeld {
      if leadingMarkDrag != nil, let point { extendLeadingMarkDrag(to: point) }
      return
    }
    let next = point.flatMap { leadingMarkSpot(at: $0) }
    guard next != leadingMarkHover else { return }
    leadingMarkHover = next
    publishLeadingMark()
  }

  func beginLeadingMarkDrag(_ spot: LeadingMarkSpot) {
    leadingMarkHeld = true
    leadingMarkHover = nil
    leadingMarkDrag = LeadingMarkDrag(anchor: spot, end: spot, version: currentContent?.version)
    publishLeadingMark()
  }

  func extendLeadingMarkDrag(to point: CGPoint, position: SIMD2<Double>? = nil) {
    guard var drag = leadingMarkDrag, let text = currentContent?.text else { return }
    guard drag.version == currentContent?.version else { return cancelLeadingMarkDrag() }
    let clamped = min(max(point.y, topInset), max(topInset, size.height - 0.5))
    let y = Double(clamped - topInset) + (position ?? scrollPosition).y
    let row = rows.reach(from: drag.anchor, towardY: y, lineCount: text.lineCount)
    guard row != drag.end.row, let end = rows.spot(of: row, lineCount: text.lineCount) else {
      return
    }
    drag.end = end
    leadingMarkDrag = drag
    publishLeadingMark()
  }

  func finishLeadingMarkDrag() {
    leadingMarkHeld = false
    guard let drag = leadingMarkDrag else { return }
    transact {
      leadingMarkDrag = nil
      publishLeadingMark()
      guard drag.version == currentContent?.version else { return }
      let (first, last) = drag.ordered(in: rows)
      leadingMarkTarget?.surface(self, didMarkFrom: first.line, to: last.line)
    }
  }

  func releaseLeadingMark() {
    leadingMarkHeld = false
    cancelLeadingMarkDrag()
  }

  func cancelLeadingMarkDrag() {
    guard leadingMarkDrag != nil else { return }
    leadingMarkDrag = nil
    publishLeadingMark()
  }

  func publishLeadingMark() {
    let material: LeadingMarkMaterial? = presentation.leadingMark.flatMap { mark in
      guard leadingMarkHover != nil || leadingMarkDrag != nil else { return nil }
      return LeadingMarkMaterial(
        look: leadingMarkLook, size: mark.size, hover: leadingMarkHover?.row,
        range: leadingMarkDrag.map { drag in
          let (first, last) = drag.ordered(in: rows)
          return (first.row, last.row)
        })
    }
    write { $0.leadingMark = material }
  }

  func paintLeadingMark() {
    guard let mark = presentation.leadingMark else {
      leadingMarkLook = nil
      return
    }
    let look = ZonePainter.Look(
      appearance: appearance, space: space, scale: scale)
    let layer = ZoneLayer(elements: [
      .image(ZoneImage(frame: CGRect(origin: .zero, size: mark.size), image: mark.image))
    ])
    leadingMarkLook =
      painter.paint(
        ZonePicture(height: mark.size.height, layers: [(.zero, layer)]), look, serial: { _ in 0 }
      ).material
  }
}
