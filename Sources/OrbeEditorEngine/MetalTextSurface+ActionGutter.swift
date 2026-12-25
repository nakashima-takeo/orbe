import AppKit
import OrbeEditorCore

struct ActionGutterButtonIcons: Sendable {
  var normal: ZonePixels?
  var hover: ZonePixels?
}

extension MetalTextSurface {
  func gutterButton(atGutterX localX: CGFloat, contentY y: Double) -> Int? {
    guard let gutter = arrangement.actionGutter, let text = currentContent?.text else { return nil }
    guard localX >= 0, localX < gutter.width else { return nil }
    switch rows.item(atY: y) {
    case .line(let row, let segment):
      guard segment == 0, (0..<text.lineCount).contains(row),
        let span = rows.lineSpan(ofLine: row), span.line == row, let buttons = span.gutterButtons
      else { return nil }
      let offsetY = CGFloat(y - rows.y(ofLine: row))
      return gutter.hitButton(
        in: buttons, localX: localX, offsetFromRowTop: offsetY, lineHeight: config.lineHeight)?.id
    case .block(let block):
      guard case .lines(let lines) = rows.contents[block] else { return nil }
      let found = rows.inserted(atY: y, block: block)
      guard found.segment == 0, lines.indices.contains(found.line),
        let buttons = lines[found.line].gutterButtons
      else { return nil }
      let rowTop =
        rows.top(ofBlock: block)
        + Double(rows.insertedHeight(before: found.line, inBlock: block)) * rows.lineHeight
      let offsetY = CGFloat(y - rowTop)
      return gutter.hitButton(
        in: buttons, localX: localX, offsetFromRowTop: offsetY, lineHeight: config.lineHeight)?.id
    case .band:
      return nil
    }
  }

  func hoverGutterButton(_ id: Int?) {
    guard id != gutterButtonHover else { return }
    gutterButtonHover = id
    write { $0.gutterButtonHover = id }
  }

  func pressGutterButton(_ id: Int) {
    transact { actionGutterTarget?.surface(self, didPressGutterButton: id) }
  }

  func hoverFromPairDivider(fold: Int?, gutterButton: Int?) {
    hoverLeadingMark(at: nil)
    hoverNumberSelect(at: nil)
    hoverFoldBand(fold)
    hoverGutterButton(gutterButton)
    if let previous = hoveredButton {
      hoveredButton = nil
      zones[previous.zone]?.zone.zone(.exited(previous.id))
    }
  }

  func paintActionGutter() {
    transact {
      guard let gutter = presentation.actionGutter, !gutter.buttons.isEmpty else {
        guard !gutterButtonIcons.isEmpty else { return }
        gutterButtonIcons = []
        zoneImagesChanged = true
        write { $0.gutterButtonIcons = [] }
        return
      }
      let look = ZonePainter.Look(appearance: appearance, space: space, scale: scale)
      let icons: [ActionGutterButtonIcons] = gutter.buttons.map { style in
        ActionGutterButtonIcons(
          normal: painter.pixels(style.icon, size: gutter.iconSize, look),
          hover: painter.pixels(style.hoverIcon, size: gutter.iconSize, look))
      }
      gutterButtonIcons = icons
      zoneImagesChanged = true
      write { $0.gutterButtonIcons = icons }
    }
  }
}
