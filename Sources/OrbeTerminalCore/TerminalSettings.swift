public struct TerminalSettings: Equatable, Sendable {
  public struct Color: Equatable, Sendable {
    public var red: UInt8
    public var green: UInt8
    public var blue: UInt8

    public init(red: UInt8, green: UInt8, blue: UInt8) {
      self.red = red
      self.green = green
      self.blue = blue
    }
  }

  public enum ColorScheme: CaseIterable, Sendable {
    case light
    case dark
  }

  public enum CursorStyle: CaseIterable, Sendable {
    case bar
    case block
    case underline
    case hollowBlock
  }

  public enum CursorBlink: CaseIterable, Sendable {
    case unset
    case blinking
    case steady
  }

  public static let paletteCount = 256

  public var colorScheme: ColorScheme
  public var foreground: Color
  public var background: Color
  public var cursorColor: Color?
  public private(set) var palette: [Color]
  public var cursorStyle: CursorStyle
  public var cursorBlink: CursorBlink
  public var imageStorageLimit: UInt64
  public var imageTemporaryDirectory: String
  public var reportsTitle: Bool
  public var reportsChecksum: Bool
  public var checksumExtension: UInt8
  public var allowsClipboardWrite: Bool
  public var ghosttyVersion: String

  public init(
    colorScheme: ColorScheme, foreground: Color, background: Color, cursorColor: Color?,
    palette: [Color], cursorStyle: CursorStyle, cursorBlink: CursorBlink,
    imageStorageLimit: UInt64, imageTemporaryDirectory: String, reportsTitle: Bool,
    reportsChecksum: Bool, checksumExtension: UInt8, allowsClipboardWrite: Bool,
    ghosttyVersion: String
  ) {
    precondition(palette.count == Self.paletteCount)
    self.colorScheme = colorScheme
    self.foreground = foreground
    self.background = background
    self.cursorColor = cursorColor
    self.palette = palette
    self.cursorStyle = cursorStyle
    self.cursorBlink = cursorBlink
    self.imageStorageLimit = imageStorageLimit
    self.imageTemporaryDirectory = imageTemporaryDirectory
    self.reportsTitle = reportsTitle
    self.reportsChecksum = reportsChecksum
    self.checksumExtension = checksumExtension
    self.allowsClipboardWrite = allowsClipboardWrite
    self.ghosttyVersion = ghosttyVersion
  }
}
