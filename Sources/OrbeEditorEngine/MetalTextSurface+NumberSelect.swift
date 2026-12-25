import AppKit
import OrbeEditorCore
import simd

struct NumberSelectDragMaterial: Equatable, Sendable {
  var first: LeadingMarkRow
  var last: LeadingMarkRow
  var group: Int
  var selecting: Bool
}

struct NumberSelectDrag {
  var anchor: NumberSelectSpot
  var end: NumberSelectSpot
  var selecting: Bool
  var moved: Bool
  var version: Int?

  func ordered(in rows: RowLayout) -> (first: NumberSelectSpot, last: NumberSelectSpot) {
    rows.precedes(end.row, anchor.row) ? (end, anchor) : (anchor, end)
  }
}

extension MetalTextSurface {
  func numberSelectTarget(at point: CGPoint) -> NumberSelectSpot? {
    guard rows.hasNumberSelect, let text = currentContent?.text,
      overviewArea(at: point) == nil, point.y >= topInset
    else { return nil }
    let gutter = surfaceLayout.gutter
    guard point.x >= gutter.numbersStart, point.x < gutter.width - gutter.numbersInset else {
      return nil
    }
    let y = Double(point.y - topInset) + scrollPosition.y
    return rows.numberSelectSpot(atY: y, lineCount: text.lineCount)
  }

  func pressedRow(at point: CGPoint) -> (row: NumberSelectRow, group: Int?)? {
    guard let text = currentContent?.text, point.y >= topInset else { return nil }
    return rows.pressedRow(
      atY: Double(point.y - topInset) + scrollPosition.y, lineCount: text.lineCount)
  }

  func isNumberRowSelected(at point: CGPoint) -> Bool {
    guard let pressed = pressedRow(at: point), let group = pressed.group else { return false }
    return numberSelectTarget?.surface(self, isNumberRowSelected: pressed.row, group: group)
      ?? false
  }

  func hoverNumberSelect(at point: CGPoint?) {
    if numberSelectHeld {
      if numberSelectDrag != nil, let point { extendNumberSelectDrag(to: point) }
      return
    }
    let next = point.flatMap { numberSelectTarget(at: $0) }
    guard next != numberSelectHover else { return }
    numberSelectHover = next
    publishNumberSelect()
  }

  func pressNumberSelect(_ spot: NumberSelectSpot, extending: Bool) -> Bool {
    if extending {
      transact {
        numberSelectTarget?.surface(
          self, didSelectNumbers: .extend(to: spot.target, group: spot.group))
      }
      return false
    }
    let selected =
      numberSelectTarget?.surface(self, isNumberRowSelected: spot.target, group: spot.group)
      ?? false
    beginNumberSelectDrag(spot, selecting: !selected)
    return true
  }

  func beginNumberSelectDrag(_ spot: NumberSelectSpot, selecting: Bool) {
    numberSelectHeld = true
    numberSelectHover = nil
    numberSelectDrag = NumberSelectDrag(
      anchor: spot, end: spot, selecting: selecting, moved: false, version: currentContent?.version)
    publishNumberSelect()
  }

  func extendNumberSelectDrag(to point: CGPoint, position: SIMD2<Double>? = nil) {
    guard var drag = numberSelectDrag, let text = currentContent?.text else { return }
    guard drag.version == currentContent?.version else { return cancelNumberSelectDrag() }
    let clamped = min(max(point.y, topInset), max(topInset, size.height - 0.5))
    let y = Double(clamped - topInset) + (position ?? scrollPosition).y
    let row = rows.reach(from: drag.anchor, towardY: y, lineCount: text.lineCount)
    guard row != drag.end.row, let end = rows.numberSelectSpot(of: row, lineCount: text.lineCount)
    else { return }
    drag.end = end
    drag.moved = true
    numberSelectDrag = drag
    publishNumberSelect()
  }

  func finishNumberSelectDrag() {
    numberSelectHeld = false
    guard let drag = numberSelectDrag else { return }
    transact {
      numberSelectDrag = nil
      publishNumberSelect()
      guard drag.version == currentContent?.version else { return }
      if drag.moved {
        let (first, last) = drag.ordered(in: rows)
        numberSelectTarget?.surface(
          self,
          didSelectNumbers: .drag(
            from: first.target, to: last.target, group: drag.anchor.group,
            selecting: drag.selecting))
      } else {
        numberSelectTarget?.surface(
          self, didSelectNumbers: .toggle(drag.anchor.target, group: drag.anchor.group))
      }
    }
  }

  func releaseNumberSelect() {
    numberSelectHeld = false
    cancelNumberSelectDrag()
  }

  func cancelNumberSelectDrag() {
    guard numberSelectDrag != nil else { return }
    numberSelectDrag = nil
    publishNumberSelect()
  }

  func publishNumberSelect() {
    let hover = numberSelectHover?.row
    let drag = numberSelectDrag.map { drag in
      let (first, last) = drag.ordered(in: rows)
      return NumberSelectDragMaterial(
        first: first.row, last: last.row, group: drag.anchor.group, selecting: drag.selecting)
    }
    write {
      $0.numberSelectHover = hover
      $0.numberSelectDrag = drag
    }
  }

  func contentTop(of target: NumberSelectRow, group: Int) -> Double? {
    guard let text = currentContent?.text else { return nil }
    switch target {
    case .document(let line):
      guard (0..<text.lineCount).contains(line),
        rows.lineSpan(ofLine: line)?.numberSelectGroup == group
      else { return nil }
      return rows.extent(of: .document(line)).top
    case .inserted(let source, let line):
      for block in rows.contents.indices {
        guard case .lines(let run) = rows.contents[block] else { continue }
        for offset in run.indices
        where run[offset].source == source && run[offset].line == line
          && run[offset].numberSelectGroup == group
        {
          return rows.extent(of: .inserted(block: block, line: offset)).top
        }
      }
      return nil
    }
  }
}
