import AppKit

public struct ActionGutter: Equatable {
  public struct Fill: Equatable {
    public var background: NSColor
    public var lineColor: NSColor

    public init(background: NSColor, lineColor: NSColor) {
      self.background = background
      self.lineColor = lineColor
    }
  }

  public struct ButtonStyle: Equatable {
    public var background: NSColor?
    public var border: NSColor?
    public var icon: NSImage
    public var hoverBackground: NSColor?
    public var hoverBorder: NSColor?
    public var hoverIcon: NSImage

    public init(
      background: NSColor? = nil, border: NSColor? = nil, icon: NSImage,
      hoverBackground: NSColor? = nil, hoverBorder: NSColor? = nil, hoverIcon: NSImage
    ) {
      self.background = background
      self.border = border
      self.icon = icon
      self.hoverBackground = hoverBackground
      self.hoverBorder = hoverBorder
      self.hoverIcon = hoverIcon
    }

    public static func == (lhs: ButtonStyle, rhs: ButtonStyle) -> Bool {
      lhs.background == rhs.background && lhs.border == rhs.border && lhs.icon === rhs.icon
        && lhs.hoverBackground == rhs.hoverBackground && lhs.hoverBorder == rhs.hoverBorder
        && lhs.hoverIcon === rhs.hoverIcon
    }
  }

  public var width: CGFloat
  public var lineColor: NSColor
  public var fills: [Fill]
  public var buttonSize: CGSize
  public var buttonGap: CGFloat
  public var buttonRadius: CGFloat
  public var iconSize: CGSize
  public var buttons: [ButtonStyle]

  public init(
    width: CGFloat, lineColor: NSColor, fills: [Fill] = [], buttonSize: CGSize,
    buttonGap: CGFloat, buttonRadius: CGFloat, iconSize: CGSize, buttons: [ButtonStyle] = []
  ) {
    self.width = width
    self.lineColor = lineColor
    self.fills = fills
    self.buttonSize = buttonSize
    self.buttonGap = buttonGap
    self.buttonRadius = buttonRadius
    self.iconSize = iconSize
    self.buttons = buttons
  }
}
