import CoreGraphics
import CoreText
import Metal

final class GlyphAtlas {
  struct Entry {
    var u: Int16
    var v: Int16
    var w: Int16
    var h: Int16
    var left: Int16
    var top: Int16
    var page: UInt8
    var isColor: Bool
    var bearing: Float
  }

  static let monoPageSize = 2048
  static let colorPageSize = 1024
  static let maximumPages = 8

  static func subpixelVariants(scale: CGFloat) -> Int { scale >= 3 ? 1 : (scale >= 2 ? 2 : 3) }

  let scale: CGFloat
  let space: CGColorSpace
  let variants: Int
  private let fonts: FontRegistry
  private let device: MTLDevice
  private(set) var monoPages: [MTLTexture] = []
  private(set) var colorPages: [MTLTexture] = []
  private var monoPackers: [ShelfPacker] = []
  private var colorPackers: [ShelfPacker] = []
  private var entries: [Entry] = []
  private var tables: [[Int32]] = []
  private(set) var isFull = false
  private var placed = 0
  private var holdsEarlierFrames = false

  init(device: MTLDevice, scale: CGFloat, space: CGColorSpace, fonts: FontRegistry) {
    self.device = device
    self.scale = scale
    self.space = space
    self.fonts = fonts
    variants = Self.subpixelVariants(scale: scale)
  }

  func beginFrame() {
    holdsEarlierFrames = placed > 0
  }

  func reset() {
    placed = 0
    entries.removeAll()
    tables.removeAll()
    monoPackers = monoPackers.map { ShelfPacker(size: $0.size) }
    colorPackers = colorPackers.map { ShelfPacker(size: $0.size) }
    isFull = false
  }

  func glyph(font: UInt16, glyph: CGGlyph, x: Double, dilation: Int) -> (Entry, pen: Double)? {
    if fonts.isColor(font) {
      guard let entry = entry(font: font, glyph: glyph, variant: 0, dilation: 0) else { return nil }
      let bearing = Double(entry.bearing)
      return (entry, (x + bearing).rounded() - bearing.rounded())
    }
    let n = Double(variants)
    let quantized = (x * n + 1e-3).rounded(.down)
    let whole = (quantized / n).rounded(.down)
    let variant = Int(quantized - whole * n)
    guard let entry = entry(font: font, glyph: glyph, variant: variant, dilation: dilation) else {
      return nil
    }
    return (entry, whole)
  }

  private func entry(font: UInt16, glyph: CGGlyph, variant: Int, dilation: Int) -> Entry? {
    let table = (Int(font) * variants + variant) * DilationProbe.levels + dilation
    let index = Int(glyph)
    if table < tables.count, index < tables[table].count, tables[table][index] > 0 {
      let entry = entries[Int(tables[table][index]) - 1]
      return entry.w == 0 ? nil : entry
    }
    guard let entry = rasterize(font: font, glyph: glyph, variant: variant, dilation: dilation)
    else { return nil }
    if table >= tables.count {
      tables.append(contentsOf: repeatElement([], count: table + 1 - tables.count))
    }
    if index >= tables[table].count {
      let count = min(Int(CGGlyph.max) + 1, max(index + 1, tables[table].count * 2))
      tables[table].append(contentsOf: repeatElement(0, count: count - tables[table].count))
    }
    entries.append(entry)
    tables[table][index] = Int32(entries.count)
    return entry.w == 0 ? nil : entry
  }

  private func rasterize(font id: UInt16, glyph: CGGlyph, variant: Int, dilation: Int) -> Entry? {
    let (font, isColor) = fonts.font(id)
    let empty = Entry(
      u: 0, v: 0, w: 0, h: 0, left: 0, top: 0, page: 0, isColor: false, bearing: 0)
    var glyph = glyph
    var rect = CGRect.zero
    CTFontGetBoundingRectsForGlyphs(font, .horizontal, &glyph, &rect, 1)
    guard !rect.isEmpty else { return empty }
    let shift = CGFloat(variant) / CGFloat(variants)
    let x0 = Int((rect.minX * scale + shift).rounded(.down)) - 1
    let x1 = Int((rect.maxX * scale + shift).rounded(.up)) + 1
    let y0 = Int((rect.minY * scale).rounded(.down)) - 1
    let y1 = Int((rect.maxY * scale).rounded(.up)) + 1
    let w = x1 - x0
    let h = y1 - y0
    guard w > 0, h > 0, w < 512, h < 512 else { return empty }
    let bytesPerPixel = isColor ? 4 : 1
    var bytes = [UInt8](repeating: 0, count: w * h * bytesPerPixel)
    let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
      let context =
        isColor
        ? CGContext(
          data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        : CGContext(
          data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue)
      guard let context else { return false }
      context.setAllowsAntialiasing(true)
      context.setShouldAntialias(true)
      context.setAllowsFontSubpixelPositioning(true)
      context.setShouldSubpixelPositionFonts(true)
      context.setAllowsFontSubpixelQuantization(true)
      context.setShouldSubpixelQuantizeFonts(true)
      if let fill = DilationProbe.fill(level: dilation) {
        context.setAllowsFontSmoothing(true)
        context.setShouldSmoothFonts(true)
        context.setFillColor(gray: fill, alpha: 1)
      } else {
        context.setShouldSmoothFonts(false)
        context.setFillColor(gray: 0, alpha: 1)
      }
      context.translateBy(x: CGFloat(-x0) + shift, y: CGFloat(-y0))
      context.scaleBy(x: scale, y: scale)
      var origin = CGPoint.zero
      CTFontDrawGlyphs(font, &glyph, &origin, 1, context)
      return true
    }
    guard drawn, let slot = place(w, h, color: isColor) else { return nil }
    placed += 1
    let texture = isColor ? colorPages[slot.page] : monoPages[slot.page]
    texture.replace(
      region: MTLRegionMake2D(slot.x, slot.y, w, h), mipmapLevel: 0, withBytes: bytes,
      bytesPerRow: w * bytesPerPixel)
    return Entry(
      u: Int16(slot.x), v: Int16(slot.y), w: Int16(w), h: Int16(h), left: Int16(x0),
      top: Int16(y1), page: UInt8(slot.page), isColor: isColor, bearing: Float(rect.minX * scale))
  }

  private struct Slot {
    var page: Int
    var x: Int
    var y: Int
  }

  private func place(_ w: Int, _ h: Int, color: Bool) -> Slot? {
    let count = color ? colorPackers.count : monoPackers.count
    for page in 0..<count {
      let spot = color ? colorPackers[page].place(w, h) : monoPackers[page].place(w, h)
      if let spot { return Slot(page: page, x: spot.x, y: spot.y) }
    }
    guard count < Self.maximumPages, addPage(color: color) else {
      isFull = holdsEarlierFrames
      return nil
    }
    let spot = color ? colorPackers[count].place(w, h) : monoPackers[count].place(w, h)
    return spot.map { Slot(page: count, x: $0.x, y: $0.y) }
  }

  private func addPage(color: Bool) -> Bool {
    let size = color ? Self.colorPageSize : Self.monoPageSize
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: color ? .rgba8Unorm : .r8Unorm, width: size, height: size, mipmapped: false)
    descriptor.usage = .shaderRead
    descriptor.storageMode = .shared
    guard let texture = device.makeTexture(descriptor: descriptor) else { return false }
    if color {
      colorPages.append(texture)
      colorPackers.append(ShelfPacker(size: size))
    } else {
      monoPages.append(texture)
      monoPackers.append(ShelfPacker(size: size))
    }
    return true
  }
}

struct ShelfPacker {
  static let gap = 1

  let size: Int
  private struct Shelf {
    var y: Int
    var h: Int
    var x: Int
  }

  private var shelves: [Shelf] = []
  private var nextY = 0

  init(size: Int) {
    self.size = size
  }

  mutating func place(_ w: Int, _ h: Int) -> (x: Int, y: Int)? {
    let pw = w + Self.gap
    let ph = h + Self.gap
    for i in shelves.indices
    where shelves[i].h >= ph && shelves[i].h <= ph + ph / 3 && shelves[i].x + pw <= size {
      let x = shelves[i].x
      shelves[i].x += pw
      return (x, shelves[i].y)
    }
    guard nextY + ph <= size, pw <= size else { return nil }
    shelves.append(Shelf(y: nextY, h: ph, x: pw))
    defer { nextY += ph }
    return (0, nextY)
  }
}
