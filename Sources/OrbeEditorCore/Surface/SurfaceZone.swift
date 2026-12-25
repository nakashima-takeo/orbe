import AppKit

@MainActor
public protocol SurfaceZone: AnyObject {
  func picture(width: CGFloat) -> ZonePicture
  func zone(_ event: ZoneEvent)
  func menu(at point: CGPoint, selection: ZoneMenuSelection?) -> ZoneMenu?
}

extension SurfaceZone {
  public func menu(at point: CGPoint, selection: ZoneMenuSelection?) -> ZoneMenu? { nil }
}

public struct ZoneMenuSelection: Equatable {
  public let id: AnyHashable
  public let text: String
  public let containsPoint: Bool

  public init(id: AnyHashable, text: String, containsPoint: Bool) {
    self.id = id
    self.text = text
    self.containsPoint = containsPoint
  }
}

public struct ZoneMenu {
  public let menu: NSMenu
  public let includesSelection: Bool

  public init(menu: NSMenu, includesSelection: Bool) {
    self.menu = menu
    self.includesSelection = includesSelection
  }
}

public enum ZoneEvent: Equatable {
  case entered(AnyHashable)
  case exited(AnyHashable)
  case pressed(AnyHashable)
}

public struct ZonePicture {
  public var height: CGFloat
  public var layers: [(origin: CGPoint, layer: ZoneLayer)]

  public init(height: CGFloat, layers: [(origin: CGPoint, layer: ZoneLayer)] = []) {
    self.height = height
    self.layers = layers
  }
}

public final class ZoneLayer: @unchecked Sendable {
  public let elements: [ZoneElement]
  public let texts: [ZoneText]

  public init(elements: [ZoneElement] = [], texts: [ZoneText] = []) {
    self.elements = elements
    self.texts = texts
  }
}

public enum ZoneElement {
  case box(ZoneBox)
  case text(ZoneTextLine)
  case image(ZoneImage)
  case button(ZoneButton)
  case field(ZoneField)
}

public struct ZoneBox {
  public var frame: CGRect
  public var radius: Radius
  public var fill: NSColor?
  public var stroke: Stroke?
  public var shadow: Shadow?

  public struct Radius: Equatable, ExpressibleByFloatLiteral, ExpressibleByIntegerLiteral {
    public var topLeft: CGFloat
    public var topRight: CGFloat
    public var bottomRight: CGFloat
    public var bottomLeft: CGFloat

    public init(topLeft: CGFloat, topRight: CGFloat, bottomRight: CGFloat, bottomLeft: CGFloat) {
      self.topLeft = topLeft
      self.topRight = topRight
      self.bottomRight = bottomRight
      self.bottomLeft = bottomLeft
    }

    public init(top: CGFloat, bottom: CGFloat) {
      self.init(topLeft: top, topRight: top, bottomRight: bottom, bottomLeft: bottom)
    }

    public init(_ radius: CGFloat) {
      self.init(top: radius, bottom: radius)
    }

    public init(floatLiteral value: Double) { self.init(CGFloat(value)) }
    public init(integerLiteral value: Int) { self.init(CGFloat(value)) }
  }

  public struct Stroke {
    public var color: NSColor
    public var width: CGFloat

    public init(color: NSColor, width: CGFloat) {
      self.color = color
      self.width = width
    }
  }

  public struct Shadow {
    public var color: NSColor
    public var offset: CGFloat
    public var blur: CGFloat

    public init(color: NSColor, offset: CGFloat, blur: CGFloat) {
      self.color = color
      self.offset = offset
      self.blur = blur
    }
  }

  public init(
    frame: CGRect, radius: Radius = 0, fill: NSColor? = nil, stroke: Stroke? = nil,
    shadow: Shadow? = nil
  ) {
    self.frame = frame
    self.radius = radius
    self.fill = fill
    self.stroke = stroke
    self.shadow = shadow
  }
}

public struct ZoneTextRun {
  public var string: String
  public var font: NSFont
  public var color: NSColor

  public init(_ string: String, font: NSFont, color: NSColor) {
    self.string = string
    self.font = font
    self.color = color
  }
}

public struct ZoneTextLine {
  public var origin: CGPoint
  public var runs: [ZoneTextRun]

  public init(origin: CGPoint, runs: [ZoneTextRun]) {
    self.origin = origin
    self.runs = runs
  }
}

public struct ZoneText {
  public let id: AnyHashable
  public let typeset: ZoneTypeset
  public let origins: [CGPoint]

  public init(id: AnyHashable, typeset: ZoneTypeset, origins: [CGPoint]) {
    precondition(origins.count == typeset.lines.count, "選べる文の原点は組んだ行と同じ数")
    self.id = id
    self.typeset = typeset
    self.origins = origins
  }
}

public struct ZoneStyledText: Equatable, Sendable {
  public private(set) var string = ""
  public private(set) var styles: [ZoneTextStyle] = []

  public init() {}

  public init(_ runs: [(String, ZoneTextStyle)]) {
    for (string, style) in runs { append(string, style) }
  }

  public mutating func append(_ string: String, _ style: ZoneTextStyle) {
    var style = style
    style.length = string.utf16.count
    self.string += string
    styles.append(style)
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.styles == rhs.styles && lhs.string.utf16.elementsEqual(rhs.string.utf16)
  }
}

public struct ZoneTextStyle: Equatable, Sendable {
  public internal(set) var length = 0
  public var font: CTFont {
    get { typeface.font }
    set { typeface = Typeface(font: newValue) }
  }
  public var color: NSColor
  public var leadingPadding: CGFloat
  public var trailingPadding: CGFloat
  public var kern: CGFloat
  private var typeface: Typeface

  public init(font: NSFont, color: NSColor, padding: CGFloat = 0, kern: CGFloat = 0) {
    self.typeface = Typeface(font: font as CTFont)
    self.color = color
    self.leadingPadding = padding
    self.trailingPadding = padding
    self.kern = kern
  }

  var bare: ZoneTextStyle {
    var style = self
    style.leadingPadding = 0
    style.trailingPadding = 0
    return style
  }

  private struct Typeface: Equatable, @unchecked Sendable {
    let font: CTFont
  }
}

public struct ZoneImage {
  public var frame: CGRect
  public var image: NSImage

  public init(frame: CGRect, image: NSImage) {
    self.frame = frame
    self.image = image
  }
}

public struct ZoneButton {
  public var id: AnyHashable
  public var frame: CGRect
  public var cursor: NSCursor
  public var linkPreview: String?

  public init(
    id: AnyHashable, frame: CGRect, cursor: NSCursor = .pointingHand,
    linkPreview: String? = nil
  ) {
    self.id = id
    self.frame = frame
    self.cursor = cursor
    self.linkPreview = linkPreview
  }
}

public struct ZoneField {
  public var frame: CGRect
  public var field: ZoneTextField

  public init(frame: CGRect, field: ZoneTextField) {
    self.frame = frame
    self.field = field
  }
}
