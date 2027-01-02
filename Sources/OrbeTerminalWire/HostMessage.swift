import Foundation
import OrbeTerminalCore

public enum HostMessage: Equatable, Sendable {
  case hello(ghosttyCommit: String?, executable: String?)
  case unsupported(kind: UInt8)
  case attached
  case refused(Refusal)
  case state(TerminalState)
  case snapshot([UInt8])
  case screenEnd
  case output([UInt8])
  case title(String)
  case workingDirectory(String)
  case passwordInput(Bool)
  case exited(ShellExit)
  case text([UInt8])
  case textEnd
  case listedTerminal(RunningTerminal)
  case terminalListEnd
  case swapRefused(reason: String)
  case atPrompt(Bool)
  case reports([TerminalReport])
  case ending
  case grid(TerminalGrid)
  case inputDiscarded(owner: String)
}

public enum Refusal: Error, Equatable, Sendable {
  case idInUse
  case terminalNotFound
  case launchFailed(errno: Int32)
  case unknown
}

public struct TerminalState: Equatable, Sendable {
  public var title: String?
  public var workingDirectory: String
  public var isReadingPassword: Bool
  public var isAtPrompt: Bool
  // 続いて届く画面に入れた履歴の行数。画面が続かない状態と、行数を載せない版の端末ホストでは nil。
  public var historyRows: Int?

  public init(
    title: String?, workingDirectory: String, isReadingPassword: Bool, isAtPrompt: Bool,
    historyRows: Int? = nil
  ) {
    self.title = title
    self.workingDirectory = workingDirectory
    self.isReadingPassword = isReadingPassword
    self.isAtPrompt = isAtPrompt
    self.historyRows = historyRows
  }
}

public struct TerminalGrid: Equatable, Sendable {
  public var columns: UInt16
  public var rows: UInt16
  public var isInControl: Bool
  // 主の画面が操作中のときも、操作中の画面が無いときも nil。
  public var controller: String?

  public init(columns: UInt16, rows: UInt16, isInControl: Bool, controller: String?) {
    self.columns = columns
    self.rows = rows
    self.isInControl = isInControl
    self.controller = controller
  }
}

public struct RunningTerminal: Equatable, Sendable {
  public var id: TerminalID
  public var title: String?
  public var workingDirectory: String
  public var kept: Data?

  public init(id: TerminalID, title: String?, workingDirectory: String, kept: Data?) {
    self.id = id
    self.title = title
    self.workingDirectory = workingDirectory
    self.kept = kept
  }
}

extension HostMessage {
  // 143 は、返事の無い種別 13 に対応する番号なので使わない。
  private enum Kind: UInt8 {
    case hello = 129
    case unsupported = 130
    case attached = 131
    case refused = 132
    case state = 133
    case snapshot = 134
    case screenEnd = 135
    case output = 136
    case title = 137
    case workingDirectory = 138
    case passwordInput = 139
    case exited = 140
    case text = 141
    case listedTerminal = 142
    case swapRefused = 144
    case atPrompt = 145
    case reports = 146
    case ending = 147
    case grid = 148
    case inputDiscarded = 149
  }

  public var frames: [Frame] {
    switch self {
    case .hello(let commit, let executable):
      [Self.frame(.hello, WireHello(ghosttyCommit: commit, executable: executable))]
    case .unsupported(let kind): [Self.frame(.unsupported, WireUnsupported(kind: kind))]
    case .attached: [Frame(kind: Kind.attached.rawValue, payload: [])]
    case .refused(let refusal): [Self.frame(.refused, WireRefusal(value: refusal))]
    case .state(let state): [Self.frame(.state, WireState(value: state))]
    case .snapshot(let bytes): Frame.chunks(kind: Kind.snapshot.rawValue, bytes)
    case .screenEnd: [Frame(kind: Kind.screenEnd.rawValue, payload: [])]
    case .output(let bytes): Frame.chunks(kind: Kind.output.rawValue, bytes)
    case .title(let title): [Self.frame(.title, WireTitle(title: title))]
    case .workingDirectory(let path):
      [Self.frame(.workingDirectory, WireWorkingDirectory(workingDirectory: path))]
    case .passwordInput(let isReading):
      [Self.frame(.passwordInput, WirePasswordInput(passwordInput: isReading))]
    case .exited(let exit): [Self.frame(.exited, WireExit(value: exit))]
    case .text(let bytes): Frame.chunks(kind: Kind.text.rawValue, bytes)
    case .textEnd: [Frame(kind: Kind.text.rawValue, payload: [])]
    case .listedTerminal(let terminal):
      [Self.frame(.listedTerminal, WireRunningTerminal(value: terminal))]
    case .terminalListEnd: [Frame(kind: Kind.listedTerminal.rawValue, payload: [])]
    case .swapRefused(let reason): [Self.frame(.swapRefused, WireSwapRefusal(reason: reason))]
    case .atPrompt(let isAtPrompt): [Self.frame(.atPrompt, WirePrompt(atPrompt: isAtPrompt))]
    case .reports(let reports): [Self.frame(.reports, WireReports(reports: reports))]
    case .ending: [Frame(kind: Kind.ending.rawValue, payload: [])]
    case .grid(let grid): [Self.frame(.grid, WireGrid(value: grid))]
    case .inputDiscarded(let owner): [Self.frame(.inputDiscarded, WireInputOwner(owner: owner))]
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
      case .hello:
        content(WireHello.self).map {
          .hello(ghosttyCommit: $0.ghosttyCommit, executable: $0.executable)
        }
      case .unsupported: content(WireUnsupported.self).map { .unsupported(kind: $0.kind) }
      case .attached: .attached
      case .refused: content(WireRefusal.self).map { .refused($0.value) }
      case .state: content(WireState.self).map { .state($0.value) }
      case .snapshot: .snapshot(frame.payload)
      case .screenEnd: .screenEnd
      case .output: .output(frame.payload)
      case .title: content(WireTitle.self).map { .title($0.title) }
      case .workingDirectory:
        content(WireWorkingDirectory.self).map { .workingDirectory($0.workingDirectory) }
      case .passwordInput:
        content(WirePasswordInput.self).map { .passwordInput($0.passwordInput) }
      case .exited: content(WireExit.self).map { .exited($0.value) }
      case .text: frame.payload.isEmpty ? .textEnd : .text(frame.payload)
      case .listedTerminal:
        frame.payload.isEmpty
          ? .terminalListEnd
          : content(WireRunningTerminal.self).map { .listedTerminal($0.value) }
      case .swapRefused: content(WireSwapRefusal.self).map { .swapRefused(reason: $0.reason) }
      case .atPrompt: content(WirePrompt.self).map { .atPrompt($0.atPrompt) }
      case .reports: content(WireReports.self).map { .reports($0.reports.compactMap(\.value)) }
      case .ending: .ending
      case .grid: content(WireGrid.self).map { .grid($0.value) }
      case .inputDiscarded: content(WireInputOwner.self).map { .inputDiscarded(owner: $0.owner) }
      case nil: nil
      }
    guard let message else { return nil }
    self = message
  }
}
