import Foundation

public enum TerminalUpdate: Equatable, Sendable {
  case colors(Colors)
  case grid(Grid)
  case screenStart(ScreenStart)
  case output(Data)
  case screenEnd
  case passwordInput(Bool)
  case exited(Exit)
  case closed(ClosedReason)

  public struct Color: Codable, Equatable, Sendable {
    public let red: UInt8
    public let green: UInt8
    public let blue: UInt8

    public init(red: UInt8, green: UInt8, blue: UInt8) {
      self.red = red
      self.green = green
      self.blue = blue
    }

    // 0xRRGGBB の整数 1 つで表す。
    public init(from decoder: any Decoder) throws {
      let container = try decoder.singleValueContainer()
      let value = try container.decode(UInt32.self)
      guard value <= 0xFFFFFF else {
        throw DecodingError.dataCorruptedError(in: container, debugDescription: "not a color")
      }
      self.init(
        red: UInt8(value >> 16), green: UInt8(value >> 8 & 0xFF), blue: UInt8(value & 0xFF))
    }

    public func encode(to encoder: any Encoder) throws {
      var container = encoder.singleValueContainer()
      try container.encode(UInt32(red) << 16 | UInt32(green) << 8 | UInt32(blue))
    }
  }

  public struct Colors: Codable, Equatable, Sendable {
    public static let paletteCount = 256

    public let foreground: Color
    public let background: Color
    public let cursor: Color?
    public let palette: [Color]

    public init?(foreground: Color, background: Color, cursor: Color?, palette: [Color]) {
      self.foreground = foreground
      self.background = background
      self.cursor = cursor
      self.palette = palette
      guard isWithinLimits else { return nil }
    }
  }

  public struct Grid: Codable, Equatable, Sendable {
    public let columns: Int
    public let rows: Int
    public let isInControl: Bool
    // 操作中なのが相手の Mac の画面のときも、操作中の画面が無いときも nil。
    public let controller: String?

    public init?(columns: Int, rows: Int, isInControl: Bool, controller: String?) {
      self.columns = columns
      self.rows = rows
      self.isInControl = isInControl
      self.controller = controller
      guard isWithinLimits else { return nil }
    }
  }

  public struct ScreenStart: Codable, Equatable, Sendable {
    public let historyRows: Int

    public init?(historyRows: Int) {
      self.historyRows = historyRows
      guard isWithinLimits else { return nil }
    }
  }

  public struct Exit: Equatable, Sendable {
    public let status: Status
    public let runtimeMilliseconds: Int

    public init?(_ status: Status, runtimeMilliseconds: Int) {
      self.status = status
      self.runtimeMilliseconds = runtimeMilliseconds
      guard isWithinLimits else { return nil }
    }
  }

  public enum ClosedReason: String, Codable, Sendable {
    case tabClosed = "tab_closed"
    case notAllowed = "not_allowed"
    case failed
    case unknown

    public init(from decoder: any Decoder) throws {
      let name = try decoder.singleValueContainer().decode(String.self)
      self = Self(rawValue: name) ?? .unknown
    }
  }
}

extension TerminalUpdate.Colors: TerminalFields {
  var isWithinLimits: Bool { palette.count == Self.paletteCount }
}

extension TerminalUpdate.Grid: TerminalFields {
  var isWithinLimits: Bool {
    TerminalLimits.columns.contains(columns) && TerminalLimits.rows.contains(rows)
      && (controller?.utf8.count ?? 0) <= TerminalLimits.nameLength
  }
}

extension TerminalUpdate.ScreenStart: TerminalFields {
  var isWithinLimits: Bool { TerminalLimits.historyRows.contains(historyRows) }
}

extension TerminalUpdate.Exit: TerminalFields {
  public enum Status: Equatable, Sendable {
    case code(Int32)
    case signal(Int32)
  }

  private enum CodingKeys: CodingKey {
    case code, signal, runtimeMilliseconds
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let code = try container.decodeIfPresent(Int32.self, forKey: .code)
    let signal = try container.decodeIfPresent(Int32.self, forKey: .signal)
    switch (code, signal) {
    case (let code?, nil): status = .code(code)
    case (nil, let signal?): status = .signal(signal)
    case (nil, nil), (_?, _?):
      throw DecodingError.dataCorruptedError(
        forKey: .code, in: container, debugDescription: "either a code or a signal")
    }
    runtimeMilliseconds = try container.decode(Int.self, forKey: .runtimeMilliseconds)
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch status {
    case .code(let code): try container.encode(code, forKey: .code)
    case .signal(let signal): try container.encode(signal, forKey: .signal)
    }
    try container.encode(runtimeMilliseconds, forKey: .runtimeMilliseconds)
  }

  var isWithinLimits: Bool {
    if case .signal(let signal) = status, !(1...127).contains(signal) { return false }
    return runtimeMilliseconds >= 0
  }
}

private struct PasswordInput: TerminalFields {
  let reading: Bool

  var isWithinLimits: Bool { true }
}

private struct Closed: TerminalFields {
  let reason: TerminalUpdate.ClosedReason

  var isWithinLimits: Bool { true }
}

extension TerminalUpdate: TerminalMessage {
  private enum Kind: UInt8 {
    case colors = 129
    case grid = 130
    case screenStart = 131
    case output = 132
    case screenEnd = 133
    case passwordInput = 134
    case exited = 135
    case closed = 136
  }

  static func decode(kind: UInt8, _ content: Data) throws(SecureChannelFailure) -> Self? {
    switch Kind(rawValue: kind) {
    case .colors: .colors(try Colors(json: content))
    case .grid: .grid(try Grid(json: content))
    case .screenStart: .screenStart(try ScreenStart(json: content))
    case .output: .output(content)
    case .screenEnd: .screenEnd
    case .passwordInput: .passwordInput(try PasswordInput(json: content).reading)
    case .exited: .exited(try Exit(json: content))
    case .closed: .closed(try Closed(json: content).reason)
    case nil: nil
    }
  }

  var encoded: (kind: UInt8, content: Data) {
    let (kind, content): (Kind, Data) =
      switch self {
      case .colors(let colors): (.colors, colors.json)
      case .grid(let grid): (.grid, grid.json)
      case .screenStart(let start): (.screenStart, start.json)
      case .output(let bytes): (.output, bytes)
      case .screenEnd: (.screenEnd, Data())
      case .passwordInput(let isReading): (.passwordInput, PasswordInput(reading: isReading).json)
      case .exited(let exit): (.exited, exit.json)
      case .closed(let reason): (.closed, Closed(reason: reason).json)
      }
    return (kind.rawValue, content)
  }

  var effect: TerminalStreamEffect {
    if case .closed = self { .close } else { .none }
  }
}

extension TerminalUpdate: SecretHolding {}
