import AppKit

public struct SurfacePresentation: Equatable {
  public var showsMinimap: Bool
  public var numberColumns: Int
  public var numbersOwnLines: Bool
  public var numberWidth: CGFloat?
  public var numberTrailing: CGFloat?
  public var signWidth: CGFloat
  public var showsMarks: Bool
  public var lineStyles: [LineStyle]
  public var lineOverrides: [LineOverride]
  public var characterStyles: [CharacterStyle]
  public var leadingMark: LeadingMark?
  public var gapStyle: Int?
  public var foldBand: FoldBand?
  public var rowBands: [RowBand]
  public var actionGutter: ActionGutter?
  public var numberSelectHover: NSColor?
  public var numberSelectDragOverride: Int?
  public var linkSchemes: LinkDetector.Schemes

  public init(
    showsMinimap: Bool = true, numberColumns: Int = 1, numbersOwnLines: Bool = true,
    numberWidth: CGFloat? = nil,
    numberTrailing: CGFloat? = nil, signWidth: CGFloat = 0, showsMarks: Bool = true,
    lineStyles: [LineStyle] = [], lineOverrides: [LineOverride] = [],
    characterStyles: [CharacterStyle] = [], leadingMark: LeadingMark? = nil, gapStyle: Int? = nil,
    foldBand: FoldBand? = nil,
    rowBands: [RowBand] = [], actionGutter: ActionGutter? = nil,
    numberSelectHover: NSColor? = nil, numberSelectDragOverride: Int? = nil,
    linkSchemes: LinkDetector.Schemes = .all
  ) {
    precondition(numberColumns == 1 || numberColumns == 2, "番号の列は 1 か 2")
    self.showsMinimap = showsMinimap
    self.numberColumns = numberColumns
    self.numbersOwnLines = numbersOwnLines
    self.numberWidth = numberWidth
    self.numberTrailing = numberTrailing
    self.signWidth = signWidth
    self.showsMarks = showsMarks
    self.lineStyles = lineStyles
    self.lineOverrides = lineOverrides
    self.characterStyles = characterStyles
    self.leadingMark = leadingMark
    self.gapStyle = gapStyle
    self.foldBand = foldBand
    self.rowBands = rowBands
    self.actionGutter = actionGutter
    self.numberSelectHover = numberSelectHover
    self.numberSelectDragOverride = numberSelectDragOverride
    self.linkSchemes = linkSchemes
  }

  public static var code: SurfacePresentation { SurfacePresentation() }
}

public struct LeadingBar: Equatable {
  public var width: CGFloat
  public var color: NSColor

  public init(width: CGFloat, color: NSColor) {
    self.width = width
    self.color = color
  }
}

public struct LineStyle: Equatable {
  public var background: LineBackground?
  public var underlay: NSColor?
  public var leadingBar: LeadingBar?
  public var sign: String?
  public var signColor: NSColor?

  public init(
    background: LineBackground? = nil, underlay: NSColor? = nil, leadingBar: LeadingBar? = nil,
    sign: String? = nil, signColor: NSColor? = nil
  ) {
    self.background = background
    self.underlay = underlay
    self.leadingBar = leadingBar
    self.sign = sign
    self.signColor = signColor
  }
}

public enum LineBackground: Equatable {
  case color(NSColor)
  case hatch(color: NSColor, width: CGFloat, spacing: CGFloat)
}

public struct LineOverride: Equatable {
  public var background: NSColor?
  public var overlay: NSColor?
  public var numberBackground: NSColor?
  public var numberColor: NSColor?
  public var markColor: NSColor?

  public init(
    background: NSColor? = nil, overlay: NSColor? = nil, numberBackground: NSColor? = nil,
    numberColor: NSColor? = nil, markColor: NSColor? = nil
  ) {
    self.background = background
    self.overlay = overlay
    self.numberBackground = numberBackground
    self.numberColor = numberColor
    self.markColor = markColor
  }
}

public struct LeadingMark: Equatable {
  public var width: CGFloat
  public var lineWidth: CGFloat
  public var lineColor: NSColor
  public var size: CGSize
  public var image: NSImage
  public var dragOverride: Int?

  public init(
    width: CGFloat, lineWidth: CGFloat, lineColor: NSColor, size: CGSize, image: NSImage,
    dragOverride: Int?
  ) {
    self.width = width
    self.lineWidth = lineWidth
    self.lineColor = lineColor
    self.size = size
    self.image = image
    self.dragOverride = dragOverride
  }
}

public struct FoldBand: Equatable {
  public var height: CGFloat
  public var background: NSColor
  public var hoverBackground: NSColor
  public var lineColor: NSColor
  public var lineWidth: CGFloat
  public var label: FoldBandLabel?

  public init(
    height: CGFloat, background: NSColor, hoverBackground: NSColor, lineColor: NSColor,
    lineWidth: CGFloat, label: FoldBandLabel?
  ) {
    self.height = height
    self.background = background
    self.hoverBackground = hoverBackground
    self.lineColor = lineColor
    self.lineWidth = lineWidth
    self.label = label
  }
}

public struct FoldBandLabel: Equatable {
  public var leading: CGFloat
  public var imageSize: CGFloat
  public var image: NSImage
  public var hoverImage: NSImage
  public var spacing: CGFloat
  public var font: NSFont
  public var color: NSColor
  public var hoverColor: NSColor
  public var text: FoldBandText

  public init(
    leading: CGFloat, imageSize: CGFloat, image: NSImage, hoverImage: NSImage, spacing: CGFloat,
    font: NSFont, color: NSColor, hoverColor: NSColor, text: FoldBandText
  ) {
    self.leading = leading
    self.imageSize = imageSize
    self.image = image
    self.hoverImage = hoverImage
    self.spacing = spacing
    self.font = font
    self.color = color
    self.hoverColor = hoverColor
    self.text = text
  }
}

public final class FoldBandText: Equatable, Sendable {
  public let make: @Sendable (Int) -> String

  public init(_ make: @escaping @Sendable (Int) -> String) {
    self.make = make
  }

  public static func == (lhs: FoldBandText, rhs: FoldBandText) -> Bool { lhs === rhs }
}

public struct RowBand: Equatable {
  public var height: CGFloat
  public var background: NSColor
  public var topLine: BandLine?
  public var leadingBar: LeadingBar?
  public var leading: Leading?
  public var trailing: Trailing?

  public struct Dash: Equatable, Sendable {
    public var on: CGFloat
    public var off: CGFloat

    public init(on: CGFloat, off: CGFloat) {
      self.on = on
      self.off = off
    }
  }

  public struct BandLine: Equatable {
    public var color: NSColor
    public var width: CGFloat
    public var dash: Dash?

    public init(color: NSColor, width: CGFloat, dash: Dash? = nil) {
      self.color = color
      self.width = width
      self.dash = dash
    }
  }

  public struct Label: Equatable {
    public var text: String
    public var font: NSFont
    public var color: NSColor

    public init(text: String, font: NSFont, color: NSColor) {
      self.text = text
      self.font = font
      self.color = color
    }
  }

  public struct Icon: Equatable {
    public var image: NSImage
    public var size: CGFloat
    public var spacing: CGFloat

    public init(image: NSImage, size: CGFloat, spacing: CGFloat) {
      self.image = image
      self.size = size
      self.spacing = spacing
    }

    public static func == (lhs: Icon, rhs: Icon) -> Bool {
      lhs.image === rhs.image && lhs.size == rhs.size && lhs.spacing == rhs.spacing
    }
  }

  public struct Subtitle: Equatable {
    public var label: Label
    public var spacing: CGFloat

    public init(label: Label, spacing: CGFloat) {
      self.label = label
      self.spacing = spacing
    }
  }

  public struct Leading: Equatable {
    public var inset: CGFloat
    public var icon: Icon?
    public var title: Label
    public var subtitle: Subtitle?

    public init(inset: CGFloat, icon: Icon? = nil, title: Label, subtitle: Subtitle? = nil) {
      self.inset = inset
      self.icon = icon
      self.title = title
      self.subtitle = subtitle
    }
  }

  public struct Trailing: Equatable {
    public var inset: CGFloat
    public var label: Label

    public init(inset: CGFloat, label: Label) {
      self.inset = inset
      self.label = label
    }
  }

  public init(
    height: CGFloat, background: NSColor, topLine: BandLine? = nil, leadingBar: LeadingBar? = nil,
    leading: Leading? = nil, trailing: Trailing? = nil
  ) {
    self.height = height
    self.background = background
    self.topLine = topLine
    self.leadingBar = leadingBar
    self.leading = leading
    self.trailing = trailing
  }
}
