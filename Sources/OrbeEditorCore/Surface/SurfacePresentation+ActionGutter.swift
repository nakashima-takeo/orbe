import AppKit

/// 操作ガター——差分画面に出す幅固定の操作列。
/// 単一面では面の左端に置き、並列（`StackSection.Body.pair`）では左右の面の間の境
/// （`StackLayout.Divider.Style.gutter`）に描く。色は名前つき（dynamic）の NSColor を渡し、
/// 外観は描くときに解く。アイコン画像は同一性で比べる。
public struct ActionGutter: Equatable {
  /// 行のガター塗り（背景と境界 1px 線）。`LineSpan.gutterFill`・`InsertedLine.gutterFill` が番号で指す。
  public struct Fill: Equatable {
    public var background: NSColor
    public var lineColor: NSColor

    public init(background: NSColor, lineColor: NSColor) {
      self.background = background
      self.lineColor = lineColor
    }
  }

  /// ガターボタンの見た目（通常時・ホバー時の背景・枠線・アイコン）。`GutterButton.style` が番号で指す。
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

  /// ガターの幅（pt）。
  public var width: CGFloat
  /// 通常の境界 1px 罫線の色。
  public var lineColor: NSColor
  /// ガター塗り一覧。
  public var fills: [Fill]
  /// ボタン 1 つの大きさ（pt）。
  public var buttonSize: CGSize
  /// 左右スロット間の隙間（pt）。
  public var buttonGap: CGFloat
  /// ボタンの角丸半径（pt）。
  public var buttonRadius: CGFloat
  /// ボタン内アイコンの大きさ（pt）。
  public var iconSize: CGSize
  /// ボタンスタイル一覧。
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
