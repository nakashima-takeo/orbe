import AppKit
import OrbeEditorCore

/// 操作ガターのボタン 1 種（通常・ホバー）のアイコン画素。
struct ActionGutterButtonIcons: Sendable {
  var normal: ZonePixels?
  var hover: ZonePixels?
}

/// 操作ガター（→ `ActionGutter`）の当たり・ホバー・押下・アイコン描画。単一面と並列中央ガター（左面を情報源に共有）の
/// どちらも `FrameMaterial.gutterButtonHover` の 1 系統で状態を持つ。
extension MetalTextSurface {
  /// ガター左端からの横位置 `localX`（pt）と縦の並びの座標 `contentY`（pt）にあるボタンの id（無ければ nil）。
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

  /// 操作ガターのボタンのホバーを `id`（無ければ nil）へ移す。
  func hoverGutterButton(_ id: Int?) {
    guard id != gutterButtonHover else { return }
    gutterButtonHover = id
    write { $0.gutterButtonHover = id }
  }

  /// 操作ガターのボタン `id` を押して同じボタンの上で離した——受け手へ知らせる。
  func pressGutterButton(_ id: Int) {
    transact { actionGutterTarget?.surface(self, didPressGutterButton: id) }
  }

  /// 並列中央ガター上のポインタから、左面の畳み帯・操作ガターボタンのホバーを直接更新する。
  /// 移す間に起きた確定はポインタを引き直さない（今のポインタで引いている最中なので）。
  func hoverFromPairDivider(fold: Int?, gutterButton: Int?) {
    guard !hovering else { return }
    hovering = true
    defer { hovering = false }
    hoverLeadingMark(at: nil)
    hoverNumberSelect(at: nil)
    hoverFoldBand(fold)
    hoverGutterButton(gutterButton)
    if let previous = hoveredButton {
      hoveredButton = nil
      zones[previous.zone]?.zone.zone(.exited(previous.id))
    }
  }

  /// 操作ガターのボタンアイコンを外観・色空間・倍率で描き直して材料に書く。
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
