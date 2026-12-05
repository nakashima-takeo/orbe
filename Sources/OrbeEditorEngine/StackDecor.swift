import AppKit
import CoreText
import Metal

/// 面の並びが面の上に描くもの（描画スレッドだけ）——絵だけの区画の絵・境の線・見出しの絵と影・つまみを、描く順の切れ端の
/// 列にする。切れ端はそれぞれ切り取り（描く先の px）を持ち、箱 → 画像 → 字の下の図形（絵の文の選択の地）→ 字 → 色付きの字
/// → 図形の順に積む。
final class StackDecor {
  /// 切れ端 1 つ。
  struct Piece {
    var clip: MTLScissorRect
    var boxes: [BoxInstance] = []
    var images: [[GlyphInstance]] = []
    var under: [ShapeInstance] = []
    var text: [[GlyphInstance]] = []
    var color: [[GlyphInstance]] = []
    var shapes: [ShapeInstance] = []
  }

  private(set) var pieces: [Piece] = []
  /// 置けなかった字か画像があった（地図が埋まった。作り直してもう一度描く）。
  private(set) var dropped = false

  /// GPU の buffer に要る大きさ（配列ごとに 256 バイトに揃える）。
  var byteCount: Int {
    func bytes<T>(_ items: [T]) -> Int { (items.count * MemoryLayout<T>.stride + 255) & ~255 }
    return pieces.reduce(0) { total, piece in
      total + bytes(piece.boxes) + bytes(piece.under) + bytes(piece.shapes)
        + (piece.images + piece.text + piece.color).reduce(0) { $0 + bytes($1) }
    }
  }

  func reset() {
    pieces.removeAll(keepingCapacity: true)
    dropped = false
  }

  /// 描く先の大きさ（px）と倍率・字の地図・字体の番号・画像の地図。
  struct Target {
    let width: Double
    let height: Double
    let scale: Double
    let atlas: GlyphAtlas
    let fonts: FontRegistry
    let images: ImageAtlas
  }

  /// 時刻 `time` のコマで並びが面の上に描くものを積む——絵だけの区画 → 境の線（とその強調）→ 見出し（留まっていないもの → 留まっている
  /// もの。それぞれの下に影）→ 縦横のつまみ。つまみの濃さと色は、面のつまみと同じ決まり（→ `OverviewMotion`）で `motion` から出す。
  func decorate(
    _ frame: Renderer.StackFrame, motion: OverviewMotion, at time: Double, _ t: Target
  ) {
    reset()
    guard let palette = frame.material.palette else { return }
    let selection = frame.material.textSelection
    let ink = selection.map { $0.focused ? palette.selection : palette.inactiveSelection }
    func selected(_ index: Int, header: Bool) -> (rects: [CGRect], ink: FrameColor)? {
      guard let selection, let ink, selection.index == index, selection.header == header else {
        return nil
      }
      return (selection.rects, ink)
    }
    for picture in frame.pictures {
      self.picture(
        picture.picture, top: picture.top, clip: picture.clip,
        selection: selected(picture.index, header: false), t)
    }
    let split = frame.material.split
    for range in frame.dividers {
      fill(x: split.left..<split.right, y: range, palette.divider.packed, t)
    }
    if let highlight = palette.highlight, frame.dividerHighlighted {
      let center = (split.left + split.right) / 2
      for range in frame.dividers {
        fill(
          x: (center - highlight.width / 2)..<(center + highlight.width / 2), y: range,
          highlight.color.packed, t)
      }
    }
    for header in frame.headers {
      if let picture = header.picture {
        self.picture(
          picture, top: header.y, clip: header.y...(header.y + header.height),
          selection: selected(header.index, header: true), t)
      }
      if header.shadow {
        shadow(below: header.y + header.height, until: header.bottom, palette.shadow, t)
      }
    }
    let size = frame.material.size
    let input = frame.material.thumb
    let scroll = frame.scroll
    let opacity = motion.thumbOpacity(
      at: time,
      state: OverviewMotion.ScrollState(
        first: CGFloat(scroll.position.y), visible: size.height,
        contentLines: CGFloat(scroll.limits.maximum.y) + size.height, x: scroll.position.x,
        width: Double(size.width), range: scroll.limits.maximum.x),
      baselines: frame.baselines, input: input, motion: palette.motion)
    guard opacity > 0 else { return }
    for thumb in frame.thumbs {
      let rect = thumb.rect
      let ink =
        input.drag == thumb.axis.drag
        ? palette.thumbActive
        : input.pointer.map(rect.contains) == true ? palette.thumbHover : palette.thumb
      fill(
        x: Double(rect.minX)..<Double(rect.maxX), y: Double(rect.minY)..<Double(rect.maxY),
        ink.scaled(alpha: opacity), t)
    }
  }

  /// 絵 `picture` を、左上 `top`（view の pt。左端は 0）に置き、縦の範囲 `clip`（view の pt）に切り取って積む。`selection`
  /// は絵の文の選択の地（絵の座標の矩形と色）で、箱と画像の上・字の下に塗る。
  func picture(
    _ picture: ZoneMaterial, top: Double, clip: ClosedRange<Double>,
    selection: (rects: [CGRect], ink: FrameColor)? = nil, _ t: Target
  ) {
    let s = t.scale
    var piece = Piece(clip: Self.scissor(x: 0..<t.width, y: clip, t))
    guard piece.clip.height > 0 else { return }
    let origin = (left: 0.0, top: (top * s).rounded())
    for rect in selection?.rects ?? [] {
      let x0 = (Double(rect.minX) * s).rounded()
      let x1 = (Double(rect.maxX) * s).rounded()
      let y0 = (origin.top + Double(rect.minY) * s).rounded()
      let y1 = (origin.top + Double(rect.maxY) * s).rounded()
      piece.under.append(
        ShapeInstance(
          rect: SIMD4(Float(x0), Float(y0), Float(x1 - x0), Float(y1 - y0)),
          color: selection?.ink.packed ?? 0, radius: 0, kind: 0))
    }
    for (layerOrigin, layer) in picture.layers {
      let left = origin.left + Double(layerOrigin.x) * s
      let top = origin.top + Double(layerOrigin.y) * s
      for box in layer.boxes {
        piece.boxes.append(FrameBuilder.instance(box, left: left, top: top, scale: s))
      }
      for image in layer.images {
        let x = (left + Double(image.frame.minX) * s).rounded()
        let y = (top + Double(image.frame.minY) * s).rounded()
        guard y < t.height, y + Double(image.pixels.height) > 0 else { continue }
        guard let entry = t.images.entry(image.pixels) else {
          dropped = true
          continue
        }
        FrameBuilder.append(
          GlyphInstance(
            position: SIMD2(Float(x), Float(y)),
            size: SIMD2(Float(entry.width), Float(entry.height)),
            uv: SIMD2(Float(entry.x), Float(entry.y)), color: 0xFFFF_FFFF),
          to: &piece.images, page: entry.page)
      }
      for run in layer.runs { glyphs(run, left: left, top: top, into: &piece, t) }
    }
    pieces.append(piece)
  }

  /// 字の連なり `run` を、層の左上（`left`・`top`。描く先の px）から置いて切れ端に積む。
  private func glyphs(
    _ run: ZoneMaterial.Run, left: Double, top: Double, into piece: inout Piece, _ t: Target
  ) {
    let s = t.scale
    let baseline = top + Double(run.origin.y) * s
    let reach = Double(CTFontGetSize(run.font)) * 2 * s
    guard baseline + reach > 0, baseline - reach < t.height else { return }
    let font = t.fonts.id(instance: run.font)
    let x = Double(run.origin.x)
    for i in run.glyphs.indices {
      let y = run.ys.isEmpty ? baseline : baseline - Double(run.ys[i]) * s
      let glyph = FrameBuilder.Glyph(
        font: font, glyph: run.glyphs[i], x: left + (x + Double(run.xs[i])) * s, baseline: y)
      guard let placed = FrameBuilder.placed(glyph, run.ink, atlas: t.atlas) else {
        dropped = true
        continue
      }
      if placed.isColor {
        FrameBuilder.append(placed.instance, to: &piece.color, page: placed.page)
      } else {
        FrameBuilder.append(placed.instance, to: &piece.text, page: placed.page)
      }
    }
  }

  /// 矩形（view の pt）を色 `color` で塗る。
  func fill(x: Range<Double>, y: Range<Double>, _ color: UInt32, _ t: Target) {
    let s = t.scale
    let x0 = (x.lowerBound * s).rounded()
    let x1 = max(x0 + 1, (x.upperBound * s).rounded())
    let y0 = (y.lowerBound * s).rounded()
    let y1 = (y.upperBound * s).rounded()
    guard y1 > y0 else { return }
    var piece = Piece(clip: MTLScissorRect(x: 0, y: 0, width: Int(t.width), height: Int(t.height)))
    piece.shapes.append(
      ShapeInstance(
        rect: SIMD4(Float(x0), Float(y0), Float(x1 - x0), Float(y1 - y0)), color: color, radius: 0,
        kind: 0))
    pieces.append(piece)
  }

  /// 見出しの下の影——見出しの下端 `top`（view の pt）から下へ、面の上端の影と同じ濃さの勾配で、並びの幅いっぱいに。影は
  /// 見出しの区画の下端 `bottom`（view の pt）までに切り取る（この見出しを押し出している次の区画の見出しには落とさない）。
  func shadow(below top: Double, until bottom: Double, _ color: FrameColor, _ t: Target) {
    let depth = 6.0
    let s = t.scale
    let y0 = (top * s).rounded()
    var piece = Piece(clip: Self.scissor(x: 0..<t.width, y: top...max(top, bottom), t))
    guard piece.clip.height > 0 else { return }
    for row in 0..<Int((depth * s).rounded()) {
      let strength = FrameBuilder.shadowStrength((Double(row) + 0.5) / s, length: depth)
      piece.shapes.append(
        ShapeInstance(
          rect: SIMD4(0, Float(y0) + Float(row), Float(t.width), 1),
          color: color.scaled(alpha: strength), radius: 0, kind: 0))
    }
    pieces.append(piece)
  }

  /// 横の範囲 `x`（px）・縦の範囲 `y`（view の pt）の切り取り（描く先の px に収める）。
  private static func scissor(x: Range<Double>, y: ClosedRange<Double>, _ t: Target)
    -> MTLScissorRect
  {
    let s = t.scale
    let left = Int(min(max(0, x.lowerBound), t.width))
    let right = Int(min(max(Double(left), x.upperBound), t.width))
    let top = Int(min(max(0, (y.lowerBound * s).rounded()), t.height))
    let bottom = Int(min(max(Double(top), (y.upperBound * s).rounded()), t.height))
    return MTLScissorRect(x: left, y: top, width: right - left, height: bottom - top)
  }
}
