import Foundation

public enum TerminalRequest: Equatable, Sendable {
  case input(Data)
  case paste(String)
  case pasteEnd
  case pasteCancel
  case takeControl
  case resize(Size)
  case requestScreen(ScreenRequest)
  case display(Display)
  case clear
  case reset
  case close

  public struct Size: Codable, Equatable, Sendable {
    public let columns: Int
    public let rows: Int
    public let cellWidth: Int
    public let cellHeight: Int

    public init?(columns: Int, rows: Int, cellWidth: Int, cellHeight: Int) {
      self.columns = columns
      self.rows = rows
      self.cellWidth = cellWidth
      self.cellHeight = cellHeight
      guard isWithinLimits else { return nil }
    }
  }

  public struct ScreenRequest: Codable, Equatable, Sendable {
    public let size: Size
    public let historyRows: Int

    public init?(size: Size, historyRows: Int) {
      self.size = size
      self.historyRows = historyRows
      guard isWithinLimits else { return nil }
    }
  }

  public struct Display: Codable, Equatable, Sendable {
    public let receivesOutput: Bool
    public let isViewed: Bool

    public init(receivesOutput: Bool, isViewed: Bool) {
      self.receivesOutput = receivesOutput
      self.isViewed = isViewed
    }
  }
}

extension TerminalRequest.Size: TerminalFields {
  var isWithinLimits: Bool {
    TerminalLimits.columns.contains(columns) && TerminalLimits.rows.contains(rows)
      && TerminalLimits.cellLength.contains(cellWidth)
      && TerminalLimits.cellLength.contains(cellHeight)
  }
}

extension TerminalRequest.ScreenRequest: TerminalFields {
  var isWithinLimits: Bool {
    size.isWithinLimits && TerminalLimits.historyRows.contains(historyRows)
  }
}

extension TerminalRequest.Display: TerminalFields {
  var isWithinLimits: Bool { true }
}

extension TerminalRequest: TerminalMessage {
  private enum Kind: UInt8 {
    case input = 1
    case paste = 2
    case pasteEnd = 3
    case pasteCancel = 4
    case takeControl = 5
    case resize = 6
    case requestScreen = 7
    case display = 8
    case clear = 9
    case reset = 10
    case close = 11
  }

  static func decode(kind: UInt8, _ content: Data) throws(SecureChannelFailure) -> Self? {
    switch Kind(rawValue: kind) {
    case .input: return .input(content)
    case .paste:
      guard let text = String(validating: content, as: UTF8.self) else { throw .rejected }
      return .paste(text)
    case .pasteEnd: return .pasteEnd
    case .pasteCancel: return .pasteCancel
    case .takeControl: return .takeControl
    case .resize: return .resize(try Size(json: content))
    case .requestScreen: return .requestScreen(try ScreenRequest(json: content))
    case .display: return .display(try Display(json: content))
    case .clear: return .clear
    case .reset: return .reset
    case .close: return .close
    case nil: return nil
    }
  }

  var encoded: (kind: UInt8, content: Data) {
    let (kind, content): (Kind, Data) =
      switch self {
      case .input(let bytes): (.input, bytes)
      case .paste(let text): (.paste, Data(text.utf8))
      case .pasteEnd: (.pasteEnd, Data())
      case .pasteCancel: (.pasteCancel, Data())
      case .takeControl: (.takeControl, Data())
      case .resize(let size): (.resize, size.json)
      case .requestScreen(let request): (.requestScreen, request.json)
      case .display(let display): (.display, display.json)
      case .clear: (.clear, Data())
      case .reset: (.reset, Data())
      case .close: (.close, Data())
      }
    return (kind.rawValue, content)
  }

  var effect: TerminalStreamEffect {
    switch self {
    case .paste(let text): .paste(length: text.utf8.count)
    case .pasteEnd, .pasteCancel: .endOfPaste
    case .close: .close
    case .input, .takeControl, .resize, .requestScreen, .display, .clear, .reset: .none
    }
  }
}

extension TerminalRequest: SecretHolding {}
