import AppKit
import CoreText
import OrbeEditorCore

@MainActor
final class ZonePainter {
  private struct ImageKey: Hashable {
    let image: ObjectIdentifier
    let width: Int
    let height: Int
    let appearance: NSAppearance.Name
  }

  private var images: [ImageKey: (image: NSImage, pixels: ZonePixels)] = [:]
  private static var nextImage = 0
  private var imageScale: CGFloat = 0
  private var imageSpace: CGColorSpace?
  private var fonts: [String: CTFont] = [:]

  struct Look {
    var appearance: NSAppearance
    var space: CGColorSpace
    var scale: CGFloat

    var key: LookKey { LookKey(appearance: appearance.name, space: space, scale: scale) }
  }

  struct LookKey: Equatable {
    let appearance: NSAppearance.Name
    let space: CGColorSpace
    let scale: CGFloat
  }

  struct Glyphs {
    let style: Int
    let font: CTFont
    let glyphs: [CGGlyph]
    let xs: [Float]
    let ys: [Float]
  }

  struct Painted {
    var material: ZoneMaterial
    var hits: ZoneHits
    var imagesChanged: Bool
  }

  func paint(
    _ picture: ZonePicture, _ look: Look,
    reusing previous: (material: ZoneMaterial, hits: ZoneHits) = (ZoneMaterial(), ZoneHits()),
    serial: (ZoneTextField) -> Int
  ) -> Painted {
    syncImageCache(for: look)
    let key = look.key
    var known: [ObjectIdentifier: Int] = [:]
    if previous.hits.look == key {
      for (index, placed) in previous.hits.layers.enumerated() {
        known[ObjectIdentifier(placed.layer)] = index
      }
    }
    var inks = Inks(look: look)
    var copy = Copy(previous: previous.hits.labels)
    var material = ZoneMaterial()
    var hits = ZoneHits(look: key)
    var kept = Set<Int>()
    var painted: [Int] = []
    for (origin, layer) in picture.layers {
      let (layerMaterial, layerHits): (ZoneMaterial.Layer, ZoneHits.Layer)
      if let index = known[ObjectIdentifier(layer)],
        previous.material.layers[index].layer.fields.isEmpty
      {
        kept.insert(index)
        layerMaterial = previous.material.layers[index].layer
        layerHits = previous.hits.layers[index].hits
      } else {
        (layerMaterial, layerHits) = paint(
          layer, look, inks: &inks, copy: &copy, serial: serial)
        painted += layerMaterial.images.map(\.pixels.key)
      }
      material.layers.append((origin, layerMaterial))
      hits.layers.append(ZoneHits.Placed(origin: origin, layer: layer, hits: layerHits))
    }
    hits.labels = copy.labels
    let dropped = previous.material.layers.indices.filter { !kept.contains($0) }.flatMap {
      previous.material.layers[$0].layer.images.map(\.pixels.key)
    }
    return Painted(
      material: material, hits: hits, imagesChanged: dropped.sorted() != painted.sorted())
  }

  private func paint(
    _ layer: ZoneLayer, _ look: Look, inks: inout Inks, copy: inout Copy,
    serial: (ZoneTextField) -> Int
  ) -> (ZoneMaterial.Layer, ZoneHits.Layer) {
    var material = ZoneMaterial.Layer()
    var hits = ZoneHits.Layer()
    for element in layer.elements {
      switch element {
      case .box(let box):
        material.boxes.append(
          ZoneMaterial.Box(
            frame: box.frame,
            radius: SIMD4(
              Float(box.radius.topLeft), Float(box.radius.topRight),
              Float(box.radius.bottomRight), Float(box.radius.bottomLeft)),
            fill: inks.frame(box.fill),
            stroke: inks.frame(box.stroke?.color), strokeWidth: Float(box.stroke?.width ?? 0),
            shadow: inks.frame(box.shadow?.color), shadowOffset: Float(box.shadow?.offset ?? 0),
            shadowBlur: Float(box.shadow?.blur ?? 0)))
      case .text(let line):
        let runs = copy.label(line.runs) { prepared(ZoneTextLayout.line($0).runs, inks: &inks) }
        material.runs += Self.runs(
          runs, colors: line.runs.map(\.color), origin: line.origin, inks: &inks)
      case .image(let image):
        if let pixels = pixels(image, look) {
          material.images.append(ZoneMaterial.Image(frame: image.frame, pixels: pixels))
        }
      case .button(let button):
        hits.buttons.append(
          ZoneHits.Button(
            id: button.id, frame: button.frame, cursor: button.cursor,
            linkPreview: button.linkPreview))
      case .field(let field):
        hits.fields.append(ZoneHits.Field(frame: field.frame, field: field.field))
        material.fields.append(ZoneMaterial.Field(serial: serial(field.field), frame: field.frame))
      }
    }
    for text in layer.texts {
      paint(text, inks: &inks, into: &material, hits: &hits)
    }
    precondition(hits.texts.count == layer.texts.count, "選べる文のまとまりの id は絵の差し込みの中で一意")
    precondition(
      Set(hits.buttons.map(\.id)).count == hits.buttons.count, "押せる場所の id は絵の差し込みの中で一意")
    return (material, hits)
  }

  private func paint(
    _ text: ZoneText, inks: inout Inks, into material: inout ZoneMaterial.Layer,
    hits: inout ZoneHits.Layer
  ) {
    let typeset = text.typeset
    let colors = typeset.content.styles.map(\.color)
    let start = hits.lines.count
    for (index, line) in typeset.lines.enumerated() {
      let origin = text.origins[index]
      material.runs += Self.runs(
        prepared(line.runs, inks: &inks), colors: colors, origin: origin, inks: &inks)
      let metrics = typeset.metrics[index]
      hits.lines.append(
        ZoneHits.Line(
          text: text.id, origin: origin, ascent: metrics.ascent, descent: metrics.descent,
          layout: line))
    }
    hits.texts[text.id] = ZoneHits.Text(rope: typeset.rope, lines: start..<hits.lines.count)
  }

  private static func runs(
    _ glyphRuns: [Glyphs], colors: [NSColor], origin: CGPoint, inks: inout Inks
  ) -> [ZoneMaterial.Run] {
    glyphRuns.compactMap { run in
      guard colors.indices.contains(run.style) else { return nil }
      return ZoneMaterial.Run(
        font: run.font, glyphs: run.glyphs, xs: run.xs, ys: run.ys, origin: origin,
        ink: inks.ink(colors[run.style]))
    }
  }

  private func prepared(_ runs: [ZoneTextLayout.GlyphRun], inks: inout Inks) -> [Glyphs] {
    runs.map { run in
      Glyphs(
        style: run.style, font: inks.font(run.font) { canonical($0) }, glyphs: run.glyphs,
        xs: run.xs, ys: run.ys)
    }
  }

  private func canonical(_ font: CTFont) -> CTFont {
    let key = "\(CTFontCopyPostScriptName(font) as String)@\(CTFontGetSize(font))"
    if let known = fonts[key] { return known }
    fonts[key] = font
    return font
  }

  func keep(images keys: Set<Int>) {
    images = images.filter { keys.contains($0.value.pixels.key) }
  }

  func pixels(_ image: NSImage, size: CGSize, _ look: Look) -> ZonePixels? {
    pixels(ZoneImage(frame: CGRect(origin: .zero, size: size), image: image), look)
  }

  private func syncImageCache(for look: Look) {
    guard look.scale != imageScale || look.space != imageSpace else { return }
    images.removeAll()
    imageScale = look.scale
    imageSpace = look.space
  }

  private func pixels(_ image: ZoneImage, _ look: Look) -> ZonePixels? {
    syncImageCache(for: look)
    let (appearance, space, scale) = (look.appearance, look.space, look.scale)
    let width = Int((image.frame.width * scale).rounded())
    let height = Int((image.frame.height * scale).rounded())
    guard width > 0, height > 0, width <= ImageAtlas.maximumSide, height <= ImageAtlas.maximumSide
    else { return nil }
    let key = ImageKey(
      image: ObjectIdentifier(image.image), width: width, height: height,
      appearance: appearance.name)
    if let cached = images[key] { return cached.pixels }
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
      guard
        let context = CGContext(
          data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
          bytesPerRow: width * 4, space: space,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return false }
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
      appearance.performAsCurrentDrawingAppearance {
        image.image.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
      }
      NSGraphicsContext.restoreGraphicsState()
      return true
    }
    guard drawn else { return nil }
    Self.nextImage += 1
    let pixels = ZonePixels(key: Self.nextImage, width: width, height: height, bytes: bytes)
    images[key] = (image.image, pixels)
    return pixels
  }
}

private struct Copy {
  let previous: [ZoneLabelKey: [ZonePainter.Glyphs]]
  var labels: [ZoneLabelKey: [ZonePainter.Glyphs]] = [:]

  init(previous: [ZoneLabelKey: [ZonePainter.Glyphs]]) {
    self.previous = previous
  }

  mutating func label(
    _ runs: [ZoneTextRun], make: ([ZoneTextRun]) -> [ZonePainter.Glyphs]
  ) -> [ZonePainter.Glyphs] {
    let key = ZoneLabelKey(runs)
    let glyphRuns = labels[key] ?? previous[key] ?? make(runs)
    labels[key] = glyphRuns
    return glyphRuns
  }
}

@MainActor
private struct Inks {
  let look: ZonePainter.Look
  var inks: [ObjectIdentifier: InkColor] = [:]
  var frames: [ObjectIdentifier: FrameColor] = [:]
  var fonts: [ObjectIdentifier: (font: CTFont, resolved: CTFont)] = [:]

  mutating func ink(_ color: NSColor) -> InkColor {
    if let ink = inks[ObjectIdentifier(color)] { return ink }
    let ink = InkColor(color, appearance: look.appearance, space: look.space, scale: look.scale)
    inks[ObjectIdentifier(color)] = ink
    return ink
  }

  mutating func frame(_ color: NSColor?) -> FrameColor {
    guard let color else { return .clear }
    if let frame = frames[ObjectIdentifier(color)] { return frame }
    let frame = FrameColor(color, appearance: look.appearance, space: look.space)
    frames[ObjectIdentifier(color)] = frame
    return frame
  }

  mutating func font(_ font: CTFont, canonical: (CTFont) -> CTFont) -> CTFont {
    if let known = fonts[ObjectIdentifier(font)] { return known.resolved }
    let resolved = canonical(font)
    fonts[ObjectIdentifier(font)] = (font, resolved)
    return resolved
  }
}
