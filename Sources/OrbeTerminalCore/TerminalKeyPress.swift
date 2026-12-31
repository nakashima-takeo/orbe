public struct TerminalKeyPress: Equatable, Sendable {
  public enum Key: Equatable, Sendable {
    case named(NamedKey)
    case character(Unicode.Scalar)
  }

  public enum NamedKey: CaseIterable, Sendable {
    case enter
    case tab
    case escape
    case space
    case backspace
    case delete
    case up
    case down
    case left
    case right
    case home
    case end
    case pageUp
    case pageDown
  }

  public struct Modifiers: OptionSet, Sendable {
    public static let shift = Modifiers(rawValue: 1 << 0)
    public static let control = Modifiers(rawValue: 1 << 1)
    public static let alt = Modifiers(rawValue: 1 << 2)
    public static let command = Modifiers(rawValue: 1 << 3)

    public let rawValue: UInt8

    public init(rawValue: UInt8) {
      self.rawValue = rawValue
    }
  }

  public var key: Key
  public var modifiers: Modifiers

  public init(_ key: Key, modifiers: Modifiers = []) {
    self.key = key
    self.modifiers = modifiers
  }
}
