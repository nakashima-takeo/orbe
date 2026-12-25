import CoreGraphics
import CoreText
import os

enum DilationProbe {
  private static let fills: [CGFloat] = [0.16, 0.45, 0.68, 0.86, 0.97]
  static var levels: Int { fills.count + 1 }

  static func fill(level: Int) -> CGFloat? { level > 0 ? fills[level - 1] : nil }

  private struct Key: Hashable {
    var rgb: UInt32
    var scale: CGFloat
    var space: CGColorSpace
  }

  private static let cache = OSAllocatedUnfairLock<[Key: Int]>(initialState: [:])
  private static let width = 160
  private static let height = 36
  private static let sample = "mwgWa@"

  static func level(
    red: Float, green: Float, blue: Float, space: CGColorSpace, scale: CGFloat
  ) -> Int {
    let rgb = [red, green, blue].enumerated().reduce(UInt32(0)) {
      $0 | UInt32(($1.element * 255).rounded()) << (8 * UInt32($1.offset))
    }
    let key = Key(rgb: rgb, scale: scale, space: space)
    if let level = cache.withLock({ $0[key] }) { return level }
    let color = [red, green, blue].map { Double($0) }
    let luminance = 0.2126 * color[0] + 0.7152 * color[1] + 0.0722 * color[2]
    let ground = luminance > 0.5 ? 0.0 : 1.0
    let reference = drawReference(color, ground: ground, space: space, scale: scale)
    let level = (0...fills.count).min {
      error(reference, mask(level: $0, scale: scale), color, ground)
        < error(reference, mask(level: $1, scale: scale), color, ground)
    }!
    cache.withLock { $0[key] = level }
    return level
  }

  private static var font: CTFont { CTFontCreateUIFontForLanguage(.userFixedPitch, 12, nil)! }

  private static func line(_ color: CGColor) -> CTLine {
    let attributes =
      [kCTFontAttributeName: font, kCTForegroundColorAttributeName: color] as CFDictionary
    return CTLineCreateWithAttributedString(
      CFAttributedStringCreate(nil, sample as CFString, attributes)!)
  }

  private static func drawReference(
    _ color: [Double], ground: Double, space: CGColorSpace, scale: CGFloat
  ) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    bytes.withUnsafeMutableBytes { buffer in
      guard
        let context = CGContext(
          data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
          bytesPerRow: width * 4, space: space,
          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
            | CGBitmapInfo.byteOrder32Little.rawValue),
        let groundColor = CGColor(colorSpace: space, components: [ground, ground, ground, 1]),
        let ink = CGColor(colorSpace: space, components: color.map { CGFloat($0) } + [1])
      else { return }
      context.setFillColor(groundColor)
      context.fill(CGRect(x: 0, y: 0, width: width, height: height))
      context.setAllowsFontSmoothing(true)
      context.setShouldSmoothFonts(true)
      context.scaleBy(x: scale, y: scale)
      context.textPosition = CGPoint(x: 3, y: 5)
      CTLineDraw(line(ink), context)
    }
    return bytes
  }

  private static func mask(level: Int, scale: CGFloat) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: width * height)
    bytes.withUnsafeMutableBytes { buffer in
      guard
        let context = CGContext(
          data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
          bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue)
      else { return }
      context.setAllowsFontSmoothing(level > 0)
      context.setShouldSmoothFonts(level > 0)
      context.scaleBy(x: scale, y: scale)
      context.textPosition = CGPoint(x: 3, y: 5)
      CTLineDraw(line(CGColor(gray: fill(level: level) ?? 0, alpha: 1)), context)
    }
    return bytes
  }

  private static func error(
    _ reference: [UInt8], _ mask: [UInt8], _ color: [Double], _ ground: Double
  )
    -> Int
  {
    var total = 0
    for i in mask.indices {
      let a = Double(mask[i]) / 255
      for (k, channel) in [2, 1, 0].enumerated() {
        let value = Int(((color[channel] * a + ground * (1 - a)) * 255).rounded())
        total += abs(value - Int(reference[i * 4 + k]))
      }
    }
    return total
  }
}
