import CoreGraphics
import CoreText
import Foundation

public struct MinimapCharSheet: Sendable {
  public let scale: Int
  let data: [UInt8]

  private static let sampledWidth = 10
  private static let sampledHeight = 16

  public init(scale: Int, font: CTFont) {
    self.scale = scale
    data = Self.downsample(Self.sample(font: font), scale: scale)
  }

  public var glyphWidth: Int { scale }
  public var glyphHeight: Int { scale * 2 }

  public func value(_ glyph: Int, x: Int, y: Int) -> UInt8 {
    data[(glyph * glyphHeight + y) * glyphWidth + x]
  }

  public static func glyphRatio(dark: Bool) -> Double { dark ? 12.0 / 15 : 50.0 / 60 }

  public static let opacity: CGFloat = 0.9

  private static func boldFont(_ font: CTFont) -> CTFont {
    let sized = CTFontCreateCopyWithAttributes(font, CGFloat(sampledHeight), nil, nil)
    return CTFontCreateCopyWithSymbolicTraits(
      sized, CGFloat(sampledHeight), nil, .traitBold, .traitBold) ?? sized
  }

  private static func sample(font: CTFont) -> [UInt8] {
    let width = sampledWidth * MinimapLine.glyphCount
    let height = sampledHeight
    var pixels = [UInt8](repeating: 0, count: width * height)
    let bold = boldFont(font)
    pixels.withUnsafeMutableBytes { buffer in
      guard
        let context = CGContext(
          data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
          bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue)
      else { return }
      let ascent = CTFontGetAscent(bold)
      let descent = CTFontGetDescent(bold)
      let baseline = CGFloat(height) / 2 - (ascent - descent) / 2 - descent + ceil(descent)
      context.setAllowsFontSmoothing(true)
      context.setShouldSmoothFonts(true)
      context.setFillColor(gray: 1, alpha: 1)
      for (index, code) in codes.enumerated() {
        let string = String(UnicodeScalar(code).map(Character.init) ?? " ")
        let attributed = NSAttributedString(
          string: string,
          attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): bold,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
          ])
        let line = CTLineCreateWithAttributedString(attributed)
        context.textPosition = CGPoint(x: CGFloat(index * sampledWidth), y: baseline)
        CTLineDraw(line, context)
      }
    }
    return pixels
  }

  private static let codes: [UInt32] = Array(32...126) + [0xFFFD]

  private static func downsample(_ source: [UInt8], scale: Int) -> [UInt8] {
    let width = scale
    let height = scale * 2
    let rowWidth = sampledWidth * MinimapLine.glyphCount
    var values = [Double](repeating: 0, count: MinimapLine.glyphCount * width * height)
    var brightest = 0.0
    var target = 0
    for glyph in 0..<MinimapLine.glyphCount {
      let offset = glyph * sampledWidth
      for y in 0..<height {
        let y1 = Double(y) / Double(height) * Double(sampledHeight)
        let y2 = Double(y + 1) / Double(height) * Double(sampledHeight)
        for x in 0..<width {
          let x1 = Double(x) / Double(width) * Double(sampledWidth)
          let x2 = Double(x + 1) / Double(width) * Double(sampledWidth)
          var value = 0.0
          var samples = 0.0
          var sy = y1
          while sy < y2 {
            let yBalance = 1 - (sy - floor(sy))
            var sx = x1
            while sx < x2 {
              let weight = (1 - (sx - floor(sx))) * yBalance
              samples += weight
              value += Double(source[Int(floor(sy)) * rowWidth + offset + Int(floor(sx))]) * weight
              sx += 1
            }
            sy += 1
          }
          let final = value / samples
          brightest = max(brightest, final)
          values[target] = floor(min(255, final))
          target += 1
        }
      }
    }
    let adjust = brightest > 0 ? 255 / brightest : 1
    return values.map { UInt8(min(255, ($0 * adjust).rounded(.toNearestOrEven))) }
  }
}
