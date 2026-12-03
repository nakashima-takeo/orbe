import CoreText
import OrbeEditorCore

/// 畳みの帯（→ `FoldBand`）——見えている帯の地・上下の線・アイコン・字を、面の幅の層（`wide`。面の幅いっぱいの絵の差し
/// 込みと同じ層）に描く。ポインタが乗った畳み（`FrameMaterial.foldHover`）の帯は、ホバーの地・アイコン・字の色で描く。
extension FrameBuilder {
  func drawBands(_ source: Source, _ c: Context) {
    let g = c.g
    guard g.rows.hasBands, c.arrangement.foldBand != nil, c.palette.foldBand != nil else { return }
    let bottom = g.scrollY + g.height - g.top
    for index in g.rows.bands(from: g.scrollY, to: bottom, scale: g.scale)
    where g.rows.hasBand(index) {
      drawBand(
        index, top: g.top + g.rows.top(ofBand: index, scale: g.scale).rounded() - g.scrollY, source,
        c)
    }
  }

  /// 畳み `index` の帯を、上端 `top`（px）に描く。
  private func drawBand(_ index: Int, top: Double, _ source: Source, _ c: Context) {
    guard let band = c.arrangement.foldBand, let ink = c.palette.foldBand else { return }
    let hovered = source.material.foldHover == index
    let s = c.g.scale
    let width = source.material.size.width
    let box = { (frame: CGRect, fill: FrameColor) in
      Self.instance(
        ZoneMaterial.Box(
          frame: frame, radius: .zero, fill: fill, stroke: .clear, strokeWidth: 0,
          shadow: .clear, shadowOffset: 0, shadowBlur: 0), left: 0, top: top, scale: s)
    }
    wide.boxes.append(
      box(
        CGRect(x: 0, y: 0, width: width, height: band.height),
        hovered ? ink.hoverBackground : ink.background))
    wide.boxes.append(box(CGRect(x: 0, y: 0, width: width, height: band.lineWidth), ink.line))
    wide.boxes.append(
      box(
        CGRect(x: 0, y: band.height - band.lineWidth, width: width, height: band.lineWidth),
        ink.line))
    guard let label = band.label, let text = hovered ? ink.hoverText : ink.text else { return }
    if let icons = source.material.foldBandIcons {
      drawPicture(hovered ? icons.hover : icons.normal, at: (0, top), layer: .wide, source, c)
    }
    let origin = label.origin(height: band.height)
    let baseline = top + Double(origin.y) * s
    let reach = Double(CTFontGetSize(label.font)) * 2 * s
    guard baseline + reach > c.g.top, baseline - reach < c.g.height else { return }
    for run in source.zones.bandLabel(c.g.rows.fold(index).count, label) {
      let font = c.fonts.id(instance: run.font)
      for i in run.glyphs.indices {
        let y = run.ys.isEmpty ? baseline : baseline - Double(run.ys[i]) * s
        place(
          Glyph(
            font: font, glyph: run.glyphs[i], x: (Double(origin.x) + Double(run.xs[i])) * s,
            baseline: y), text, .wide, c)
      }
    }
  }
}
