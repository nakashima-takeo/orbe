import Foundation
import OrbeTerminalCore
import OrbeTerminalWire

public struct Handover {
  var lock: Int32
  var listener: Int32
  var reportListener: Int32?
  var connection: Int32?
  var openFileLimit: UInt64?
  var terminals: [TerminalHandover]
  var received: [Int32] = []
}

struct TerminalHandover {
  enum Screen {
    case copied(ScreenEncoding, Data)
    case unreadable
  }

  var id: TerminalID
  var shell: RunningShell
  var size: TerminalSize
  var launchSettings: TerminalLaunchSettings
  var settings: TerminalSettings
  var title: String?
  var isTitleSetByProgram: Bool
  var workingDirectory: String
  var kept: Data?
  var reports: [TerminalReport]
  var hasStatusToClear: Bool
  var screen: Screen?
}

extension Handover {
  private static let lengthSize = MemoryLayout<UInt64>.size

  var descriptors: [Int32] {
    [lock, listener] + [reportListener, connection].compactMap(\.self)
      + terminals.map(\.shell.pty)
  }

  // 入れ替えで受け取ったファイルは、FD_CLOEXEC が外れている。
  // 前の版だけが使うソケットを開いたまま残すと、つないだ相手が、断られずに待ち続ける。
  func takeDescriptors() {
    descriptors.forEach { _ = fcntl($0, F_SETFD, FD_CLOEXEC) }
    Set(received).subtracting(descriptors).forEach { close($0) }
  }

  func write() throws -> FileHandle {
    let file = try Self.makeUnnamedFile()
    let contents = WireJSON.encode(WireHandover(value: self))
    try withUnsafeBytes(of: UInt64(contents.count).littleEndian) {
      try file.write(contentsOf: Data($0))
    }
    try file.write(contentsOf: Data(contents))
    for case .copied(_, let bytes) in terminals.map(\.screen) { try file.write(contentsOf: bytes) }
    // 読む版が、今の位置から読む形でも読めるようにする。
    try file.seek(toOffset: 0)
    return file
  }

  public init?(readingFrom file: FileHandle) {
    guard let bytes = Self.map(file.fileDescriptor), bytes.count >= Self.lengthSize else {
      return nil
    }
    let length = bytes.withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(as: UInt64.self)) }
    let rest = bytes.dropFirst(Self.lengthSize)
    guard length <= rest.count,
      let contents = WireJSON.decode(WireHandover.self, from: Array(rest.prefix(Int(length))))
    else { return nil }
    self = contents.value(readingScreensFrom: rest.dropFirst(Int(length)))
  }

  private static func makeUnnamedFile() throws(POSIXError) -> FileHandle {
    let name = FileManager.default.temporaryDirectory.appendingPathComponent("orbe-handover.XXXXXX")
    var path = Array(name.path.utf8CString)
    let descriptor = mkostemp(&path, O_CLOEXEC)
    guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    unlink(path)
    return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
  }

  private static func map(_ descriptor: Int32) -> Data? {
    var status = stat()
    guard fstat(descriptor, &status) == 0, status.st_size > 0,
      let memory = mmap(nil, Int(status.st_size), PROT_READ, MAP_PRIVATE, descriptor, 0),
      memory != MAP_FAILED
    else { return nil }
    return Data(bytesNoCopy: memory, count: Int(status.st_size), deallocator: .unmap)
  }
}

// 違う版の端末ホストが読むので、公開した後は、項目を足すことしかできない。
private struct WireHandover: Codable {
  private enum CodingKeys: CodingKey {
    case lock, listener, reportListener, connection, openFileLimit, terminals, descriptors
  }

  private var handover: Handover
  private var terminals: [WireTerminalHandover]

  init(value: Handover) {
    handover = value
    var end = 0
    terminals = value.terminals.map { terminal in
      guard case .copied(let encoding, let bytes) = terminal.screen else {
        return WireTerminalHandover(value: terminal, screen: nil)
      }
      defer { end += bytes.count }
      return WireTerminalHandover(
        value: terminal,
        screen: WireScreenCopy(encoding: encoding.wireName, offset: end, length: bytes.count))
    }
  }

  init(from decoder: any Decoder) throws {
    let content = try decoder.container(keyedBy: CodingKeys.self)
    handover = Handover(
      lock: try content.decode(Int32.self, forKey: .lock),
      listener: try content.decode(Int32.self, forKey: .listener),
      reportListener: content.value(.reportListener, or: nil),
      connection: content.value(.connection, or: nil),
      openFileLimit: content.value(.openFileLimit, or: nil), terminals: [],
      received: content.value(.descriptors, or: []))
    // 端末を 1 つでも読み落とすと、そのシェルが止まる。試しの読み込みで見つかるよう、全体を失敗にする。
    terminals = try content.decodeIfPresent([WireTerminalHandover].self, forKey: .terminals) ?? []
  }

  func encode(to encoder: any Encoder) throws {
    var content = encoder.container(keyedBy: CodingKeys.self)
    try content.encode(handover.lock, forKey: .lock)
    try content.encode(handover.listener, forKey: .listener)
    try content.encodeIfPresent(handover.reportListener, forKey: .reportListener)
    try content.encodeIfPresent(handover.connection, forKey: .connection)
    try content.encodeIfPresent(handover.openFileLimit, forKey: .openFileLimit)
    try content.encode(terminals, forKey: .terminals)
    try content.encode(handover.descriptors, forKey: .descriptors)
  }

  func value(readingScreensFrom screens: Data) -> Handover {
    var handover = handover
    handover.terminals = terminals.map { terminal in
      var value = terminal.value
      value.screen = terminal.screen.map { $0.value(readingFrom: screens) }
      return value
    }
    return handover
  }
}

private struct WireTerminalHandover: Codable {
  private enum CodingKeys: CodingKey {
    case terminal, shellId, pty, process, startedAtNanoseconds, stopping, size
    case launchSettings, settings, title, titleSetByProgram, workingDirectory, kept, reports
    case programStatusToClear, unwritten, screen
  }

  let value: TerminalHandover
  let screen: WireScreenCopy?

  init(value: TerminalHandover, screen: WireScreenCopy?) {
    self.value = value
    self.screen = screen
  }

  init(from decoder: any Decoder) throws {
    let content = try decoder.container(keyedBy: CodingKeys.self)
    let unwritten = content.value(.unwritten, or: [WireUnwritten]())
    let startedAt: UInt64? = content.value(.startedAtNanoseconds, or: nil)
    let shell = RunningShell(
      id: content.value(.shellId, or: nil),
      pty: try content.decode(Int32.self, forKey: .pty),
      pid: try content.decode(pid_t.self, forKey: .process),
      startedAt: startedAt.map(DispatchTime.init(uptimeNanoseconds:)) ?? .now(),
      unwritten: unwritten.map(\.value).filter { !$0.bytes.isEmpty }[...],
      isStopping: content.value(.stopping, or: false))
    value = TerminalHandover(
      id: TerminalID(try content.decode(Int.self, forKey: .terminal)), shell: shell,
      size: content.value(.size, or: WireSize(.fallback)).value,
      launchSettings: content.value(.launchSettings, or: WireLaunchSettings(value: .fallback))
        .value,
      settings: content.value(.settings, or: WireSettings(value: .fallback)).value,
      title: content.value(.title, or: nil),
      isTitleSetByProgram: content.value(.titleSetByProgram, or: false),
      workingDirectory: content.value(.workingDirectory, or: ""),
      kept: content.value(.kept, or: nil),
      reports: content.value(.reports, or: [WireReport]()).compactMap(\.value),
      hasStatusToClear: content.value(.programStatusToClear, or: false),
      screen: nil)
    screen = try content.decodeIfPresent(WireScreenCopy.self, forKey: .screen)
  }

  func encode(to encoder: any Encoder) throws {
    var content = encoder.container(keyedBy: CodingKeys.self)
    try content.encode(value.id.rawValue, forKey: .terminal)
    try content.encodeIfPresent(value.shell.id, forKey: .shellId)
    try content.encode(value.shell.pty, forKey: .pty)
    try content.encode(value.shell.pid, forKey: .process)
    try content.encode(
      value.shell.startedAt.uptimeNanoseconds, forKey: .startedAtNanoseconds)
    try content.encode(value.shell.isStopping, forKey: .stopping)
    try content.encode(WireSize(value.size), forKey: .size)
    try content.encode(WireLaunchSettings(value: value.launchSettings), forKey: .launchSettings)
    try content.encode(WireSettings(value: value.settings), forKey: .settings)
    try content.encodeIfPresent(value.title, forKey: .title)
    try content.encode(value.isTitleSetByProgram, forKey: .titleSetByProgram)
    try content.encode(value.workingDirectory, forKey: .workingDirectory)
    try content.encodeIfPresent(value.kept, forKey: .kept)
    try content.encode(value.reports.map(WireReport.init), forKey: .reports)
    try content.encode(value.hasStatusToClear, forKey: .programStatusToClear)
    try content.encode(value.shell.unwritten.map(WireUnwritten.init), forKey: .unwritten)
    try content.encodeIfPresent(screen, forKey: .screen)
  }
}

private struct WireUnwritten: Codable {
  private enum CodingKeys: CodingKey {
    case bytes, reply
  }

  private var bytes: Data
  private var reply: Bool

  init(_ unwritten: RunningShell.Unwritten) {
    bytes = Data(unwritten.bytes)
    reply = unwritten.isReply
  }

  init(from decoder: any Decoder) throws {
    let content = try decoder.container(keyedBy: CodingKeys.self)
    bytes = content.value(.bytes, or: Data())
    reply = content.value(.reply, or: false)
  }

  var value: RunningShell.Unwritten {
    RunningShell.Unwritten(bytes: Array(bytes)[...], isReply: reply)
  }
}

private struct WireScreenCopy: Codable {
  var encoding: String
  var offset: Int
  var length: Int

  func value(readingFrom screens: Data) -> TerminalHandover.Screen {
    guard let encoding = ScreenEncoding.allCases.first(where: { $0.wireName == encoding }),
      offset >= 0, length >= 0, length <= screens.count, offset <= screens.count - length
    else { return .unreadable }
    return .copied(encoding, screens.dropFirst(offset).prefix(length))
  }
}

extension TerminalSize {
  fileprivate static let fallback = TerminalSize(
    columns: 80, rows: 24, cellWidth: 8, cellHeight: 16)
}
