import AppKit
import CoreText
import OrbeEditorCore

/// 畳みの帯（`FoldBand`）を描く共通構造——単一面（`FrameBuilder.wide`）と並列（`StackDecor.Piece.layers`）の
/// 両方が同じ層順（`boxes → images → text → color`）で共有する。
struct FoldBandPainter {
  struct Context {
    let scale: Double
    let visibleY: Range<Double>
    let atlas: GlyphAtlas
    let fonts: FontRegistry
    let resources: ZoneResources
  }

  struct Spec {
    let band: FoldBandArrangement
    let ink: FoldBandInk
    let icons: FoldBandIcons?
    let lineCount: Int
    let hovered: Bool
  }

  struct Rect {
    let topPx: Double
    let widthPt: Double
  }

  let spec: Spec
  let rect: Rect
  let context: Context

  /// 帯 1 本を `layers` へ積む。
  func paint(into layers: inout WideFrame) {
    let s = context.scale
    let width = CGFloat(rect.widthPt)
    guard width > 0, spec.band.height > 0 else { return }
    let box = { (frame: CGRect, fill: FrameColor) in
      FrameBuilder.instance(
        ZoneMaterial.Box(
          frame: frame, radius: .zero, fill: fill, stroke: .clear, strokeWidth: 0,
          shadow: .clear, shadowOffset: 0, shadowBlur: 0), left: 0, top: rect.topPx, scale: s)
    }
    layers.boxes.append(
      box(
        CGRect(x: 0, y: 0, width: width, height: spec.band.height),
        spec.hovered ? spec.ink.hoverBackground : spec.ink.background))
    if spec.band.lineWidth > 0 {
      layers.boxes.append(
        box(CGRect(x: 0, y: 0, width: width, height: spec.band.lineWidth), spec.ink.line))
      layers.boxes.append(
        box(
          CGRect(
            x: 0, y: spec.band.height - spec.band.lineWidth, width: width,
            height: spec.band.lineWidth),
          spec.ink.line))
    }
    guard let label = spec.band.label,
      let textInk = spec.hovered ? spec.ink.hoverText : spec.ink.text
    else { return }
    paintIcon(label, widthPx: (rect.widthPt * s).rounded(), into: &layers)
    paintText(label, ink: textInk, into: &layers)
  }

  private func paintIcon(
    _ label: FoldBandArrangement.Label, widthPx: Double, into layers: inout WideFrame
  ) {
    guard let pixels = spec.hovered ? spec.icons?.hover : spec.icons?.normal else { return }
    let s = context.scale
    let x = (Double(label.leading) * s).rounded()
    let y = (rect.topPx + Double((spec.band.height - label.imageSize) / 2) * s).rounded()
    guard x < widthPx, x + Double(pixels.width) > 0,
      y < context.visibleY.upperBound, y + Double(pixels.height) > context.visibleY.lowerBound,
      let entry = context.resources.images.entry(pixels)
    else { return }
    FrameBuilder.append(
      GlyphInstance(
        position: SIMD2(Float(x), Float(y)),
        size: SIMD2(Float(entry.width), Float(entry.height)),
        uv: SIMD2(Float(entry.x), Float(entry.y)), color: 0xFFFF_FFFF),
      to: &layers.images, page: entry.page)
  }

  private func paintText(
    _ label: FoldBandArrangement.Label, ink: InkColor, into layers: inout WideFrame
  ) {
    let s = context.scale
    let origin = label.origin(height: spec.band.height)
    let baseline = rect.topPx + Double(origin.y) * s
    let reach = Double(CTFontGetSize(label.font)) * 2 * s
    guard baseline + reach > context.visibleY.lowerBound,
      baseline - reach < context.visibleY.upperBound
    else { return }
    for run in context.resources.bandLabel(spec.lineCount, label) {
      let font = context.fonts.id(instance: run.font)
      for i in run.glyphs.indices {
        let y = run.ys.isEmpty ? baseline : baseline - Double(run.ys[i]) * s
        let glyph = FrameBuilder.Glyph(
          font: font, glyph: run.glyphs[i], x: (Double(origin.x) + Double(run.xs[i])) * s,
          baseline: y)
        guard let placed = FrameBuilder.placed(glyph, ink, atlas: context.atlas) else { continue }
        if placed.isColor {
          FrameBuilder.append(placed.instance, to: &layers.color, page: placed.page)
        } else {
          FrameBuilder.append(placed.instance, to: &layers.text, page: placed.page)
        }
      }
    }
  }
}
