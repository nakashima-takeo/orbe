import AppKit
import CoreText
import OrbeEditorCore

struct ZoneMaterial: @unchecked Sendable {
  struct Layer: @unchecked Sendable {
    var boxes: [Box] = []
    var runs: [Run] = []
    var images: [Image] = []
    var fields: [Field] = []
  }

  struct Box {
    var frame: CGRect
    var radius: SIMD4<Float>
    var fill: FrameColor
    var stroke: FrameColor
    var strokeWidth: Float
    var shadow: FrameColor
    var shadowOffset: Float
    var shadowBlur: Float
  }

  struct Run {
    var font: CTFont
    var glyphs: [CGGlyph]
    var xs: [Float]
    var ys: [Float]
    var origin: CGPoint
    var ink: InkColor
  }

  struct Image {
    var frame: CGRect
    var pixels: ZonePixels
  }

  struct Field {
    var serial: Int
    var frame: CGRect
  }

  var layers: [(origin: CGPoint, layer: Layer)] = []

  var pixelKeys: [Int] { layers.flatMap { $0.layer.images.map(\.pixels.key) } }
}

final class ZonePixels: Sendable {
  let key: Int
  let width: Int
  let height: Int
  let bytes: [UInt8]

  init(key: Int, width: Int, height: Int, bytes: [UInt8]) {
    self.key = key
    self.width = width
    self.height = height
    self.bytes = bytes
  }
}

struct ZoneSelectionMaterial: Equatable, Sendable {
  var zone: ObjectIdentifier
  var rects: [CGRect]
  var focused: Bool
}
