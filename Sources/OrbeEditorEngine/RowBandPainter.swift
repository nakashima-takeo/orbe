import AppKit
import CoreText
import OrbeEditorCore

extension ShapeInstance {
  /// 水平破線——画素の横位置 x（矩形の左端から）が線になるのは、`(x + offset)` を周期 `period` で割った余りが
  /// 線の幅 `onWidth` より小さいとき。`pattern` の並びは `hatch` と同じ。
  static func dash(
    rect: SIMD4<Float>, color: UInt32, period: Int, onWidth: Int, offset: Int = 0
  ) -> ShapeInstance {
    let clampedPeriod = min(max(1, period), hatchPeriodLimit)
    let clampedOn = min(max(1, onWidth), min(clampedPeriod, 255))
    let wrappedOffset = ((offset % clampedPeriod) + clampedPeriod) % clampedPeriod
    return ShapeInstance(
      rect: rect, color: color, radius: 0, kind: 3,
      pattern: UInt32(wrappedOffset) | UInt32(clampedPeriod) << 12 | UInt32(clampedOn) << 24)
  }
}

/// 行の境の飾り帯のラベル組版キャッシュの鍵（描画スレッド専用）。
struct RowBandLabelKey: Hashable {
  let text: String
  let font: CTFont

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.text == rhs.text && (lhs.font === rhs.font || CFEqual(lhs.font, rhs.font))
  }

  func hash(into hasher: inout Hasher) {
    hasher.combine(text)
    hasher.combine(CFHash(font))
  }
}

/// 行の境の飾り帯の 1 ラベルを組んだ結果（幅 pt とグリフ列）。
struct RowBandTypeset {
  let width: CGFloat
  let runs: [ZoneTextLayout.GlyphRun]
}

extension ZoneResources {
  /// 飾り帯のラベル `text` を書体 `font` で 1 行に組んだ結果（描画スレッド側キャッシュ）。
  func rowBandLabel(_ text: String, font: CTFont) -> RowBandTypeset {
    let key = RowBandLabelKey(text: text, font: font)
    if let cached = rowBandLabels[key] { return cached }
    if rowBandLabels.count >= Self.rowBandLabelLimit { rowBandLabels.removeAll() }
    let line = ZoneTextLayout.line([
      ZoneTextRun(text, font: font as NSFont, color: .textColor)
    ])
    let typeset = RowBandTypeset(width: line.width, runs: line.runs)
    rowBandLabels[key] = typeset
    return typeset
  }

  private static let rowBandLabelLimit = 256
}

/// 行の境の飾り帯（`RowBand`）を描く共通構造——単一面（`FrameBuilder.wide`）と並列（`StackDecor.Piece.layers`）の
/// 両方が同じ層順（`boxes → shapes → images → text → color`）で共有する。
struct RowBandPainter {
  /// 左見出しの右端と右注記の左端の間に保つ最小間隔（pt）。これを下回ると右注記を省略する。
  static let trailingGap: Double = 8

  struct Context {
    let scale: Double
    let visibleY: Range<Double>
    let atlas: GlyphAtlas
    let fonts: FontRegistry
    let resources: ZoneResources
  }

  struct Spec {
    let band: RowBandArrangement
    let ink: RowBandInk
    let icon: ZonePixels?
  }

  struct Rect {
    let topPx: Double
    let bottomPx: Double
    let widthPt: Double
  }

  let spec: Spec
  let rect: Rect
  let context: Context

  /// 帯 1 本を `layers` へ積む。アトラス満杯で置けなかった字・画像があれば true を返す。
  @discardableResult
  func paint(into layers: inout WideFrame) -> Bool {
    let heightPx = rect.bottomPx - rect.topPx
    let widthPx = (rect.widthPt * context.scale).rounded()
    guard heightPx > 0, widthPx > 0 else { return false }
    let bg = SIMD4<Float>(0, Float(rect.topPx), Float(widthPx), Float(heightPx))
    layers.boxes.append(
      BoxInstance(
        quad: bg, box: bg, radius: .zero, strokeWidth: 0, sigma: 0, shadowOffset: 0,
        fill: spec.ink.background.packed, stroke: 0, shadow: 0))
    paintLines(heightPx: heightPx, widthPx: widthPx, into: &layers)
    var dropped = false
    let leadingRightPt = paintLeading(
      heightPx: heightPx, widthPx: widthPx, into: &layers, dropped: &dropped)
    paintTrailing(leadingRightPt: leadingRightPt, into: &layers, dropped: &dropped)
    return dropped
  }

  private func paintLines(heightPx: Double, widthPx: Double, into layers: inout WideFrame) {
    let s = context.scale
    if let topLine = spec.band.topLine, let lineColor = spec.ink.topLine, topLine.width > 0 {
      let linePx = max(1, (Double(topLine.width) * s).rounded())
      let lineRect = SIMD4<Float>(0, Float(rect.topPx), Float(widthPx), Float(linePx))
      if let dash = topLine.dash {
        let onPx = max(1, Int((Double(dash.on) * s).rounded()))
        let offPx = max(0, Int((Double(dash.off) * s).rounded()))
        if offPx > 0 {
          layers.shapes.append(
            ShapeInstance.dash(
              rect: lineRect, color: lineColor.packed, period: onPx + offPx, onWidth: onPx))
        } else {
          layers.shapes.append(
            ShapeInstance(rect: lineRect, color: lineColor.packed, radius: 0, kind: 0))
        }
      } else {
        layers.shapes.append(
          ShapeInstance(rect: lineRect, color: lineColor.packed, radius: 0, kind: 0))
      }
    }
    if let barWidth = spec.band.leadingBarWidth, let barColor = spec.ink.leadingBar, barWidth > 0 {
      let barPx = (Double(barWidth) * s).rounded()
      if barPx > 0 {
        layers.shapes.append(
          ShapeInstance(
            rect: SIMD4(0, Float(rect.topPx), Float(barPx), Float(heightPx)),
            color: barColor.packed, radius: 0, kind: 0))
      }
    }
  }

  private func paintLeading(
    heightPx: Double, widthPx: Double, into layers: inout WideFrame, dropped: inout Bool
  ) -> Double {
    guard let leading = spec.band.leading else { return 0 }
    let s = context.scale
    var cursorPt = Double(leading.inset)
    if let iconSpec = leading.icon {
      if let pixels = spec.icon {
        let x = (cursorPt * s).rounded()
        let y = (rect.topPx + (heightPx - Double(iconSpec.size) * s) / 2).rounded()
        if x < widthPx, x + Double(pixels.width) > 0,
          y < context.visibleY.upperBound, y + Double(pixels.height) > context.visibleY.lowerBound
        {
          if let entry = context.resources.images.entry(pixels) {
            FrameBuilder.append(
              GlyphInstance(
                position: SIMD2(Float(x), Float(y)),
                size: SIMD2(Float(entry.width), Float(entry.height)),
                uv: SIMD2(Float(entry.x), Float(entry.y)), color: 0xFFFF_FFFF),
              to: &layers.images, page: entry.page)
          } else {
            dropped = true
          }
        }
      }
      cursorPt += Double(iconSpec.size + iconSpec.spacing)
    }
    let title = context.resources.rowBandLabel(leading.title.text, font: leading.title.font)
    if let titleInk = spec.ink.title,
      place(leading.title, runs: title.runs, xPt: cursorPt, ink: titleInk, into: &layers)
    {
      dropped = true
    }
    cursorPt += Double(title.width)
    if let subtitle = leading.subtitle {
      cursorPt += Double(subtitle.spacing)
      let sub = context.resources.rowBandLabel(subtitle.label.text, font: subtitle.label.font)
      if let subInk = spec.ink.subtitle,
        place(subtitle.label, runs: sub.runs, xPt: cursorPt, ink: subInk, into: &layers)
      {
        dropped = true
      }
      cursorPt += Double(sub.width)
    }
    return cursorPt
  }

  private func paintTrailing(
    leadingRightPt: Double, into layers: inout WideFrame, dropped: inout Bool
  ) {
    guard let trailing = spec.band.trailing, let trailingInk = spec.ink.trailing else { return }
    let typeset = context.resources.rowBandLabel(trailing.label.text, font: trailing.label.font)
    let leftPt = rect.widthPt - Double(trailing.inset) - Double(typeset.width)
    let minimumLeft = spec.band.leading != nil ? leadingRightPt + Self.trailingGap : 0
    guard leftPt >= minimumLeft else { return }
    if place(trailing.label, runs: typeset.runs, xPt: leftPt, ink: trailingInk, into: &layers) {
      dropped = true
    }
  }

  private func place(
    _ label: RowBandArrangement.Label, runs: [ZoneTextLayout.GlyphRun], xPt: Double,
    ink: InkColor, into layers: inout WideFrame
  ) -> Bool {
    let s = context.scale
    let baselinePx = rect.topPx + Double(label.baseline(height: spec.band.height)) * s
    let reach = Double(CTFontGetSize(label.font)) * 2 * s
    guard baselinePx + reach > context.visibleY.lowerBound,
      baselinePx - reach < context.visibleY.upperBound
    else { return false }
    var dropped = false
    for run in runs {
      let fontID = context.fonts.id(instance: run.font)
      for i in run.glyphs.indices {
        let y = run.ys.isEmpty ? baselinePx : baselinePx - Double(run.ys[i]) * s
        let glyph = FrameBuilder.Glyph(
          font: fontID, glyph: run.glyphs[i], x: (xPt + Double(run.xs[i])) * s, baseline: y)
        guard let placed = FrameBuilder.placed(glyph, ink, atlas: context.atlas) else {
          dropped = true
          continue
        }
        if placed.isColor {
          FrameBuilder.append(placed.instance, to: &layers.color, page: placed.page)
        } else {
          FrameBuilder.append(placed.instance, to: &layers.text, page: placed.page)
        }
      }
    }
    return dropped
  }
}
