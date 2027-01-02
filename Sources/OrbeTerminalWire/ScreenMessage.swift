import Foundation
import OrbeTerminalCore

public enum ScreenMessage: Equatable, Sendable {
  case launch(LaunchRequest)
  case open(TerminalID)
  case view(TerminalID, name: String, owner: String? = nil)
  case takeControl
  case requestScreen(size: TerminalSize, encoding: ScreenEncoding, historyRows: Int? = nil)
  case input([UInt8])
  case key(TerminalKeyPress)
  case paste([UInt8])
  case pasteEnd
  case resize(TerminalSize)
  case apply(TerminalSettings)
  case setVisible(Bool)
  case clear
  case reset
  case stop
  case readText(scrollback: Bool)
  case listTerminals
  case stopHost
  case swapHost(executable: String)
  case screenShown
  case keep(Data)
  case reportsApplied
  case leave
  case discardInput(owner: String)
  case gridReceived

  // 一覧の 1 通に base64 で入るので、1 通の上限より小さくする。
  public static let keptLimit = 1024 * 1024
  public static let nameLimit = 256
  public static let ownerLimit = 256
}

public struct LaunchRequest: Equatable, Sendable {
  // 端末ホストは、起動時の入力を、そろうまでメモリに溜める。
  public static let inputLimit = 64 * 1024 * 1024

  public var id: TerminalID
  public var arguments: [[UInt8]]
  public var environment: [[UInt8]]
  public var workingDirectory: String?
  public var size: TerminalSize
  public var launchSettings: TerminalLaunchSettings
  public var settings: TerminalSettings
  public var inputLength: Int

  public init(
    id: TerminalID, arguments: [[UInt8]], environment: [[UInt8]], workingDirectory: String?,
    size: TerminalSize, launchSettings: TerminalLaunchSettings, settings: TerminalSettings,
    inputLength: Int
  ) {
    self.id = id
    self.arguments = arguments
    self.environment = environment
    self.workingDirectory = workingDirectory
    self.size = size
    self.launchSettings = launchSettings
    self.settings = settings
    self.inputLength = inputLength
  }
}

extension ScreenMessage {
  private enum Kind: UInt8 {
    case launch = 1
    case open = 2
    case requestScreen = 3
    case input = 4
    case resize = 5
    case apply = 6
    case setVisible = 7
    case clear = 8
    case reset = 9
    case stop = 10
    case readText = 11
    case listTerminals = 12
    case stopHost = 13
    case swapHost = 14
    case screenShown = 15
    case keep = 16
    case reportsApplied = 17
    case leave = 18
    case key = 19
    case paste = 20
    case pasteEnd = 21
    case view = 22
    case takeControl = 23
    case discardInput = 24
    case gridReceived = 25
  }

  public var frames: [Frame] {
    switch self {
    case .launch(let request): [Self.frame(.launch, WireLaunchRequest(value: request))]
    case .open(let id): [Self.frame(.open, WireOpenRequest(terminal: id.rawValue))]
    case .view(let id, let name, let owner):
      [Self.frame(.view, WireViewRequest(terminal: id.rawValue, name: name, owner: owner))]
    case .takeControl: [Frame(kind: Kind.takeControl.rawValue, payload: [])]
    case .requestScreen(let size, let encoding, let historyRows):
      [
        Self.frame(
          .requestScreen,
          WireScreenRequest(size: WireSize(size), encoding: encoding, historyRows: historyRows))
      ]
    case .input(let bytes): Frame.chunks(kind: Kind.input.rawValue, bytes)
    case .key(let press): [Self.frame(.key, WireKeyPress(value: press))]
    case .paste(let text): Frame.chunks(kind: Kind.paste.rawValue, text)
    case .pasteEnd: [Frame(kind: Kind.pasteEnd.rawValue, payload: [])]
    case .resize(let size): [Self.frame(.resize, WireSize(size))]
    case .apply(let settings): [Self.frame(.apply, WireSettings(value: settings))]
    case .setVisible(let isVisible): [Self.frame(.setVisible, WireVisibility(visible: isVisible))]
    case .clear: [Frame(kind: Kind.clear.rawValue, payload: [])]
    case .reset: [Frame(kind: Kind.reset.rawValue, payload: [])]
    case .stop: [Frame(kind: Kind.stop.rawValue, payload: [])]
    case .readText(let scrollback):
      [Self.frame(.readText, WireTextRequest(scrollback: scrollback))]
    case .listTerminals: [Frame(kind: Kind.listTerminals.rawValue, payload: [])]
    case .stopHost: [Frame(kind: Kind.stopHost.rawValue, payload: [])]
    case .swapHost(let executable):
      [Self.frame(.swapHost, WireSwapRequest(executable: executable))]
    case .screenShown: [Frame(kind: Kind.screenShown.rawValue, payload: [])]
    case .keep(let value): [Frame(kind: Kind.keep.rawValue, payload: Array(value))]
    case .reportsApplied: [Frame(kind: Kind.reportsApplied.rawValue, payload: [])]
    case .leave: [Frame(kind: Kind.leave.rawValue, payload: [])]
    case .discardInput(let owner): [Self.frame(.discardInput, WireInputOwner(owner: owner))]
    case .gridReceived: [Frame(kind: Kind.gridReceived.rawValue, payload: [])]
    }
  }

  private static func frame(_ kind: Kind, _ content: some Encodable) -> Frame {
    Frame(kind: kind.rawValue, payload: WireJSON.encode(content))
  }

  public init?(_ frame: Frame) {
    func content<Content: Decodable>(_ type: Content.Type) -> Content? {
      WireJSON.decode(type, from: frame.payload)
    }
    let message: Self? =
      switch Kind(rawValue: frame.kind) {
      case .launch: content(WireLaunchRequest.self).map { .launch($0.value) }
      case .open: content(WireOpenRequest.self).map { .open(TerminalID($0.terminal)) }
      case .view:
        content(WireViewRequest.self).flatMap {
          guard $0.name.utf8.count <= Self.nameLimit,
            $0.owner.map({ $0.utf8.count <= Self.ownerLimit }) != false
          else { return nil }
          return .view(TerminalID($0.terminal), name: $0.name, owner: $0.owner)
        }
      case .takeControl: .takeControl
      case .requestScreen:
        content(WireScreenRequest.self).map {
          .requestScreen(size: $0.size.value, encoding: $0.encoding, historyRows: $0.historyRows)
        }
      case .input: .input(frame.payload)
      case .key: content(WireKeyPress.self).map { .key($0.value) }
      case .paste: .paste(frame.payload)
      case .pasteEnd: .pasteEnd
      case .resize: content(WireSize.self).map { .resize($0.value) }
      case .apply: content(WireSettings.self).map { .apply($0.value) }
      case .setVisible: content(WireVisibility.self).map { .setVisible($0.visible) }
      case .clear: .clear
      case .reset: .reset
      case .stop: .stop
      case .readText: content(WireTextRequest.self).map { .readText(scrollback: $0.scrollback) }
      case .listTerminals: .listTerminals
      case .stopHost: .stopHost
      case .swapHost: content(WireSwapRequest.self).map { .swapHost(executable: $0.executable) }
      case .screenShown: .screenShown
      case .keep: frame.payload.count <= Self.keptLimit ? .keep(Data(frame.payload)) : nil
      case .reportsApplied: .reportsApplied
      case .leave: .leave
      case .discardInput: content(WireInputOwner.self).map { .discardInput(owner: $0.owner) }
      case .gridReceived: .gridReceived
      case nil: nil
      }
    guard let message else { return nil }
    self = message
  }
}
