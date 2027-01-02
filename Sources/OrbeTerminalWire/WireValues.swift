import Foundation
import OrbeTerminalCore

package enum WireJSON {
  package static func encode(_ content: some Encodable) -> [UInt8] {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    do {
      return Array(try encoder.encode(content))
    } catch {
      preconditionFailure("通信の値を JSON にできない: \(error)")
    }
  }

  package static func decode<Content: Decodable>(_ type: Content.Type, from bytes: [UInt8])
    -> Content?
  {
    try? JSONDecoder().decode(type, from: Data(bytes))
  }
}

extension KeyedDecodingContainer {
  package func value<Value: Decodable>(_ key: Key, or fallback: Value) -> Value {
    (try? decode(Value.self, forKey: key)) ?? fallback
  }

  func named<Value: WireNamed>(_ key: Key, or fallback: Value) -> Value {
    let name = try? decode(String.self, forKey: key)
    return Value.allCases.first { $0.wireName == name } ?? fallback
  }
}

protocol WireNamed: CaseIterable {
  var wireName: String { get }
}

package struct WireSize: Codable {
  var columns: UInt16
  var rows: UInt16
  var cellWidth: UInt32
  var cellHeight: UInt32

  package init(_ size: TerminalSize) {
    columns = size.columns
    rows = size.rows
    cellWidth = size.cellWidth
    cellHeight = size.cellHeight
  }

  package var value: TerminalSize {
    TerminalSize(columns: columns, rows: rows, cellWidth: cellWidth, cellHeight: cellHeight)
  }
}

struct WireOpenRequest: Codable {
  var terminal: Int
}

struct WireViewRequest: Codable {
  var terminal: Int
  var name: String
  var owner: String?
}

struct WireInputOwner: Codable {
  var owner: String
}

struct WireScreenRequest: Codable {
  var size: WireSize
  var encoding: ScreenEncoding
  var historyRows: Int?

  private enum CodingKeys: CodingKey {
    case size, encoding, historyRows
  }

  init(size: WireSize, encoding: ScreenEncoding, historyRows: Int?) {
    self.size = size
    self.encoding = encoding
    self.historyRows = historyRows
  }

  init(from decoder: any Decoder) throws {
    let content = try decoder.container(keyedBy: CodingKeys.self)
    size = try content.decode(WireSize.self, forKey: .size)
    encoding = content.named(.encoding, or: .vt)
    let rows: Int? = content.value(.historyRows, or: nil)
    historyRows = rows.map { max(0, $0) }
  }

  func encode(to encoder: any Encoder) throws {
    var content = encoder.container(keyedBy: CodingKeys.self)
    try content.encode(size, forKey: .size)
    try content.encode(encoding.wireName, forKey: .encoding)
    try content.encodeIfPresent(historyRows, forKey: .historyRows)
  }
}

struct WireLaunchRequest: Codable {
  var value: LaunchRequest

  private enum CodingKeys: CodingKey {
    case terminal, arguments, environment, workingDirectory, size, launchSettings, settings,
      inputLength
  }

  init(value: LaunchRequest) {
    self.value = value
  }

  init(from decoder: any Decoder) throws {
    let content = try decoder.container(keyedBy: CodingKeys.self)
    let launchSettings = content.value(.launchSettings, or: WireLaunchSettings(value: .fallback))
    let inputLength = try content.decode(Int.self, forKey: .inputLength)
    guard (0...LaunchRequest.inputLimit).contains(inputLength) else {
      throw DecodingError.dataCorruptedError(
        forKey: .inputLength, in: content, debugDescription: "out of range")
    }
    value = LaunchRequest(
      id: TerminalID(try content.decode(Int.self, forKey: .terminal)),
      arguments: try content.decode([Data].self, forKey: .arguments).map(Array.init),
      environment: try content.decode([Data].self, forKey: .environment).map(Array.init),
      workingDirectory: content.value(.workingDirectory, or: nil),
      size: try content.decode(WireSize.self, forKey: .size).value,
      launchSettings: launchSettings.value,
      settings: content.value(.settings, or: WireSettings(value: .fallback)).value,
      inputLength: inputLength)
  }

  func encode(to encoder: any Encoder) throws {
    var content = encoder.container(keyedBy: CodingKeys.self)
    try content.encode(value.id.rawValue, forKey: .terminal)
    try content.encode(value.arguments.map { Data($0) }, forKey: .arguments)
    try content.encode(value.environment.map { Data($0) }, forKey: .environment)
    try content.encodeIfPresent(value.workingDirectory, forKey: .workingDirectory)
    try content.encode(WireSize(value.size), forKey: .size)
    try content.encode(WireLaunchSettings(value: value.launchSettings), forKey: .launchSettings)
    try content.encode(WireSettings(value: value.settings), forKey: .settings)
    try content.encode(value.inputLength, forKey: .inputLength)
  }
}

struct WireVisibility: Codable {
  var visible: Bool
}

struct WireTextRequest: Codable {
  var scrollback: Bool
}

struct WireHello: Codable {
  var ghosttyCommit: String?
  var executable: String?

  private enum CodingKeys: CodingKey {
    case ghosttyCommit, executable
  }

  init(ghosttyCommit: String?, executable: String?) {
    self.ghosttyCommit = ghosttyCommit
    self.executable = executable
  }

  init(from decoder: any Decoder) throws {
    let content = try decoder.container(keyedBy: CodingKeys.self)
    ghosttyCommit = content.value(.ghosttyCommit, or: nil)
    executable = content.value(.executable, or: nil)
  }
}

struct WireSwapRequest: Codable {
  var executable: String
}

struct WireSwapRefusal: Codable {
  var reason: String

  private enum CodingKeys: CodingKey {
    case reason
  }

  init(reason: String) {
    self.reason = reason
  }

  init(from decoder: any Decoder) throws {
    reason = try decoder.container(keyedBy: CodingKeys.self).value(.reason, or: "")
  }
}

struct WireUnsupported: Codable {
  var kind: UInt8
}

struct WireRefusal: Codable {
  var value: Refusal

  private enum CodingKeys: CodingKey {
    case reason, errno
  }

  init(value: Refusal) {
    self.value = value
  }

  init(from decoder: any Decoder) throws {
    let content = try decoder.container(keyedBy: CodingKeys.self)
    value =
      switch content.value(.reason, or: "") {
      case "idInUse": .idInUse
      case "terminalNotFound": .terminalNotFound
      case "launchFailed": .launchFailed(errno: content.value(.errno, or: 0))
      default: .unknown
      }
  }

  func encode(to encoder: any Encoder) throws {
    var content = encoder.container(keyedBy: CodingKeys.self)
    switch value {
    case .idInUse: try content.encode("idInUse", forKey: .reason)
    case .terminalNotFound: try content.encode("terminalNotFound", forKey: .reason)
    case .launchFailed(let errno):
      try content.encode("launchFailed", forKey: .reason)
      try content.encode(errno, forKey: .errno)
    case .unknown: try content.encode("unknown", forKey: .reason)
    }
  }
}

struct WireState: Codable {
  var value: TerminalState

  private enum CodingKeys: CodingKey {
    case title, workingDirectory, passwordInput, atPrompt, historyRows
  }

  init(value: TerminalState) {
    self.value = value
  }

  init(from decoder: any Decoder) throws {
    let content = try decoder.container(keyedBy: CodingKeys.self)
    value = TerminalState(
      title: content.value(.title, or: nil),
      workingDirectory: content.value(.workingDirectory, or: ""),
      isReadingPassword: content.value(.passwordInput, or: false),
      isAtPrompt: content.value(.atPrompt, or: false),
      historyRows: content.value(.historyRows, or: nil))
  }

  func encode(to encoder: any Encoder) throws {
    var content = encoder.container(keyedBy: CodingKeys.self)
    try content.encodeIfPresent(value.title, forKey: .title)
    try content.encode(value.workingDirectory, forKey: .workingDirectory)
    try content.encode(value.isReadingPassword, forKey: .passwordInput)
    try content.encode(value.isAtPrompt, forKey: .atPrompt)
    try content.encodeIfPresent(value.historyRows, forKey: .historyRows)
  }
}

struct WireTitle: Codable {
  var title: String
}

struct WireWorkingDirectory: Codable {
  var workingDirectory: String
}

struct WirePasswordInput: Codable {
  var passwordInput: Bool
}

struct WirePrompt: Codable {
  var atPrompt: Bool
}

struct WireGrid: Codable {
  var value: TerminalGrid

  private enum CodingKeys: CodingKey {
    case columns, rows, inControl, controller
  }

  init(value: TerminalGrid) {
    self.value = value
  }

  init(from decoder: any Decoder) throws {
    let content = try decoder.container(keyedBy: CodingKeys.self)
    value = TerminalGrid(
      columns: try content.decode(UInt16.self, forKey: .columns),
      rows: try content.decode(UInt16.self, forKey: .rows),
      isInControl: content.value(.inControl, or: false),
      controller: content.value(.controller, or: nil))
  }

  func encode(to encoder: any Encoder) throws {
    var content = encoder.container(keyedBy: CodingKeys.self)
    try content.encode(value.columns, forKey: .columns)
    try content.encode(value.rows, forKey: .rows)
    try content.encode(value.isInControl, forKey: .inControl)
    try content.encodeIfPresent(value.controller, forKey: .controller)
  }
}

struct WireReports: Codable {
  var reports: [WireReport]

  private enum CodingKeys: CodingKey {
    case reports
  }

  init(reports: [TerminalReport]) {
    self.reports = reports.map(WireReport.init)
  }

  init(from decoder: any Decoder) throws {
    reports = try decoder.container(keyedBy: CodingKeys.self).value(.reports, or: [])
  }
}

struct WireRunningTerminal: Codable {
  var value: RunningTerminal

  private enum CodingKeys: CodingKey {
    case terminal, title, workingDirectory, kept
  }

  init(value: RunningTerminal) {
    self.value = value
  }

  init(from decoder: any Decoder) throws {
    let content = try decoder.container(keyedBy: CodingKeys.self)
    value = RunningTerminal(
      id: TerminalID(try content.decode(Int.self, forKey: .terminal)),
      title: content.value(.title, or: nil),
      workingDirectory: content.value(.workingDirectory, or: ""),
      kept: content.value(.kept, or: nil))
  }

  func encode(to encoder: any Encoder) throws {
    var content = encoder.container(keyedBy: CodingKeys.self)
    try content.encode(value.id.rawValue, forKey: .terminal)
    try content.encodeIfPresent(value.title, forKey: .title)
    try content.encode(value.workingDirectory, forKey: .workingDirectory)
    try content.encodeIfPresent(value.kept, forKey: .kept)
  }
}

struct WireExit: Codable {
  var value: ShellExit

  private enum CodingKeys: CodingKey {
    case code, signal, runtimeNanoseconds
  }

  init(value: ShellExit) {
    self.value = value
  }

  init(from decoder: any Decoder) throws {
    let content = try decoder.container(keyedBy: CodingKeys.self)
    let signal: Int32? = content.value(.signal, or: nil)
    value = ShellExit(
      status: signal.map { .signal($0) } ?? .code(content.value(.code, or: 0)),
      runtime: .nanoseconds(content.value(.runtimeNanoseconds, or: Int64(0))))
  }

  func encode(to encoder: any Encoder) throws {
    var content = encoder.container(keyedBy: CodingKeys.self)
    switch value.status {
    case .code(let code): try content.encode(code, forKey: .code)
    case .signal(let signal): try content.encode(signal, forKey: .signal)
    }
    let (seconds, attoseconds) = value.runtime.components
    try content.encode(
      seconds * 1_000_000_000 + attoseconds / 1_000_000_000, forKey: .runtimeNanoseconds)
  }
}

extension ScreenEncoding: WireNamed {
  package var wireName: String {
    switch self {
    case .snapshot: "snapshot"
    case .vt: "vt"
    }
  }
}
