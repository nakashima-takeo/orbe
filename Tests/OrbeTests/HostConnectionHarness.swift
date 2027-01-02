import AppKit
import GhosttyKit
import OrbePaths
import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeTerminalHost

final class TestTerminalHost {
  let socketPath: String
  let reportSocket: String
  let server: TerminalHostServer
  private var ids: [TerminalID] = []

  init(
    at stateDirectory: URL = TestScratch.caseDir, allowedUser: uid_t = geteuid(),
    onStop: @escaping @Sendable () -> Void = {}
  ) throws {
    let paths = TerminalHostPaths(stateDirectory: stateDirectory)
    socketPath = paths.socket
    reportSocket = paths.reportSocket
    let lock = try HostInstance.waitForLock(in: stateDirectory)
    server = TerminalHostServer(
      try .open(holding: lock, at: paths, executable: ExecutableIdentity.ofThisProcess()),
      allowedUser: allowedUser)
    let lifetime = HostLifetime(onStop: onStop, onEnd: {})
    // 接続も端末も無い時間が続くと、新しい接続を受け付けなくなる。テストの間は、使われているものとして数える。
    _ = lifetime.admitConnection()
    server.start(lifetime)
  }

  func newID() -> TerminalID {
    ids.append(TerminalID(ids.count + 1))
    return ids[ids.count - 1]
  }

  func connect() throws -> Int32 { try UnixSocket.connect(to: socketPath) }
  func peer() throws -> HostPeer { HostPeer(try connect()) }

  func isRunning(_ id: TerminalID) throws -> Bool {
    let peer = try peer()
    peer.send(.open(id))
    pumpMain(until: { peer.isAttached || !peer.refusals.isEmpty }, "端末を開く要求への応答")
    return peer.isAttached
  }

  func hasTerminal(_ id: TerminalID) -> Bool { (try? server.terminal(id)) != nil }

  // 端末につながって止めると、同じ端末を止めている画面側と接続を奪い合う。
  func stop() {
    pumpMain(
      until: {
        server.stop()
        return !ids.contains(where: hasTerminal)
      }, "後片付け: シェルが終わる")
  }
}

final class HostPeer {
  private let connection: FramedConnection
  private let receiveQueue = DispatchQueue(label: "dev.orbe.tests.host-peer.receive")
  private let received = LockedBox<[HostMessage]>([])
  private let closed = LockedBox(false)
  private let answersReports = LockedBox(false)
  private var isReading = true

  init(_ descriptor: Int32) {
    connection = FramedConnection(
      descriptor: descriptor, receiveQueue: receiveQueue,
      sendQueue: DispatchQueue(label: "dev.orbe.tests.host-peer.send"))
    connection.begin(
      onFrame: { [received, answersReports, weak connection = self.connection] frame in
        guard let message = HostMessage(frame) else { return }
        received.mutate { $0.append(message) }
        if case .reports = message, answersReports.get() {
          connection?.send(ScreenMessage.reportsApplied.frames)
        }
      },
      onClose: { [closed] in closed.set(true) })
  }

  deinit {
    // 止めたままだと、接続を閉じる処理が進まない。
    startReading()
    connection.close()
  }

  var messages: [HostMessage] { received.get() }
  var isClosed: Bool { closed.get() }
  var isAttached: Bool { messages.contains(.attached) }
  var text: String { String(bytes: messages.output, encoding: .utf8) ?? "" }

  var refusals: [Refusal] {
    messages.compactMap { message in
      if case .refused(let refusal) = message { return refusal }
      return nil
    }
  }

  var unsupportedKinds: [UInt8] {
    messages.compactMap { message in
      if case .unsupported(let kind) = message { return kind }
      return nil
    }
  }

  var exits: [ShellExit] {
    messages.compactMap { message in
      if case .exited(let exit) = message { return exit }
      return nil
    }
  }

  var reports: [[TerminalReport]] { messages.reports }

  func runningTerminals() -> [RunningTerminal] {
    let start = messages.count
    send(.listTerminals)
    pumpMain(
      until: { messages[start...].contains(.terminalListEnd) }, timeout: HostProcess.timeout,
      "動いている端末の一覧が届く")
    return messages[start...].compactMap { message in
      if case .listedTerminal(let terminal) = message { return terminal }
      return nil
    }
  }

  func send(_ message: ScreenMessage) { connection.send(message.frames) }
  func send(_ frame: Frame) { connection.send([frame]) }
  func type(_ text: String) { send(.input(Array(text.utf8))) }
  func close() { connection.close() }
  func answerReports() { answersReports.set(true) }

  func stopReading() {
    receiveQueue.suspend()
    isReading = false
  }

  func startReading() {
    if !isReading { receiveQueue.resume() }
    isReading = true
  }
}

extension [HostMessage] {
  var output: [UInt8] {
    flatMap { message in
      if case .output(let bytes) = message { return bytes }
      return []
    }
  }

  var reports: [[TerminalReport]] {
    compactMap { message in
      if case .reports(let reports) = message { return reports }
      return nil
    }
  }
}

final class HostReporter {
  private let connection: FileHandle

  init(to socket: String) throws {
    connection = FileHandle(
      fileDescriptor: try UnixSocket.connect(to: socket), closeOnDealloc: true)
  }

  static func send(
    _ report: Data, to socket: String, file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let reporter = try HostReporter(to: socket)
    try reporter.write(report)
    reporter.finish()
    reporter.waitUntilTaken(file: file, line: line)
  }

  func write(_ bytes: Data) throws { try connection.write(contentsOf: bytes) }

  func finish() { shutdown(connection.fileDescriptor, SHUT_WR) }

  var isTaken: Bool {
    var byte: UInt8 = 0
    return recv(connection.fileDescriptor, &byte, 1, MSG_DONTWAIT) == 0
  }

  func waitUntilTaken(file: StaticString = #filePath, line: UInt = #line) {
    pumpMain(until: { isTaken }, "端末ホストが報告を受け取る", file: file, line: line)
  }
}

extension ScreenMessage {
  static func launch(
    _ launch: ShellLaunch, as id: TerminalID, inputLength: Int = 0
  ) -> ScreenMessage {
    .launch(
      LaunchRequest(
        id: id, arguments: launch.arguments, environment: launch.environment,
        workingDirectory: launch.workingDirectory, size: HostedShell.size,
        launchSettings: TerminalLaunchSettings(Ghostty.shared.config),
        settings: HostedShell.settings(.dark), inputLength: inputLength))
  }
}

final class HostRelay: @unchecked Sendable {
  static let titleAfterExit = "after exit"
  private static let unknownMessage = Frame(kind: 200, payload: [1])

  let screenEnd: Int32
  private let queue = DispatchQueue(label: "dev.orbe.tests.host-relay")
  private let toScreen: FramedConnection
  private let toHost: FramedConnection
  private let requested = LockedBox<[ScreenMessage]>([])
  private var held: [Frame]?
  private var isHostGone = false

  init(to host: TestTerminalHost, commit: String?, breaksSnapshots: Bool) throws {
    let path = TestScratch.caseDir.appendingPathComponent("relay.sock").path
    let listener = try UnixSocket.listen(at: path)
    defer {
      Darwin.close(listener)
      unlink(path)
    }
    screenEnd = try UnixSocket.connect(to: path)
    toScreen = FramedConnection(
      descriptor: try UnixSocket.accept(from: listener), receiveQueue: queue, sendQueue: queue)
    toHost = FramedConnection(descriptor: try host.connect(), receiveQueue: queue, sendQueue: queue)
    toHost.begin(
      onFrame: { [self] in passFromHost($0, commit: commit, breaksSnapshots: breaksSnapshots) },
      onClose: { [self] in
        isHostGone = true
        toScreen.send([Self.unknownMessage])
      })
    toScreen.begin(
      onFrame: { [self] frame in
        if let message = ScreenMessage(frame) { requested.mutate { $0.append(message) } }
        toHost.send([frame])
      },
      onDrain: { [self] in if isHostGone, held == nil { toScreen.close() } },
      onClose: { [self] in toHost.close() })
  }

  var requests: [ScreenMessage] { requested.get() }

  func reportScreenShown() { queue.sync { toHost.send(ScreenMessage.screenShown.frames) } }

  func hold() { queue.sync { held = [] } }

  func release() {
    queue.sync {
      toScreen.send(held ?? [])
      held = nil
    }
  }

  func close() { toScreen.close() }

  private func passFromHost(_ frame: Frame, commit: String?, breaksSnapshots: Bool) {
    var frames = [frame, Self.unknownMessage]
    switch HostMessage(frame) {
    case .hello(_, let executable):
      frames[0] = HostMessage.hello(ghosttyCommit: commit, executable: executable).frames[0]
    case .snapshot where breaksSnapshots: frames[0] = HostMessage.snapshot([0]).frames[0]
    case .exited: frames += HostMessage.title(Self.titleAfterExit).frames
    default: break
    }
    if held == nil { toScreen.send(frames) } else { held? += frames }
  }
}

final class ConnectedScreen {
  let connection = HostTerminalConnection()
  private(set) var surface: GhosttySurface?
  private(set) var events: [HostTerminalConnection.Event] = []
  private(set) var surfaceEvents: [TerminalEvent] = []
  private(set) var textAtExit: String?
  private let descriptor: Int32
  private var screen: HostScreen?

  init(_ descriptor: Int32) {
    self.descriptor = descriptor
    connection.onEvent = { [weak self] in self?.record($0) }
  }

  var text: String { surface?.readText(scrollback: true) ?? "" }

  var exits: [ShellExit] {
    events.compactMap { event in
      if case .exited(let exit) = event { return exit }
      return nil
    }
  }

  var hasReceivedExit: Bool { events.contains(.title(HostRelay.titleAfterExit)) }

  func launch(_ launch: ShellLaunch, as id: TerminalID) throws {
    try connection.launch(
      launch, as: id, size: HostedShell.size,
      settings: HostTerminalSettings(Ghostty.shared.config, colorScheme: .dark), over: descriptor)
  }

  func open(_ id: TerminalID, settings: TerminalSettings = HostedShell.settings(.dark)) {
    connection.open(id, settings: settings, isVisible: true, over: descriptor)
  }

  func view(_ id: TerminalID, name: String) {
    connection.view(id, name: name, isVisible: true, over: descriptor)
  }

  func startSurface() throws {
    let frame = NSRect(x: 0, y: 0, width: 800, height: 600)
    let screen = HostScreen(connection, staysOpenAfterExit: false)
    let surface = try XCTUnwrap(
      GhosttySurface(
        screen, inputs: TerminalInputQueue(connection),
        in: SurfaceView(frame: frame, terminal: TabTerminalFake())))
    surface.onEvent = { [weak self] in self?.surfaceEvents.append($0) }
    self.surface = surface
    self.screen = screen
    screen.start(surface)
  }

  func resize(width: UInt32 = 1600, height: UInt32 = 1200) {
    ghostty_surface_set_size(surface?.ptr, width, height)
  }

  func layOut(width: UInt32, height: UInt32) {
    surface?.setSize(width: width, height: height, scale: 2)
  }

  func show() throws {
    try startSurface()
    resize()
  }

  func stopScreen() { screen?.stop() }

  func type(_ text: String) { connection.write(Array(text.utf8)) }

  func textInHost(scrollback: Bool) -> String {
    var text: String?
    connection.readText(scrollback: scrollback) { text = $0 }
    pumpMain(until: { text != nil }, "端末ホストから画面の文字が届く")
    return text ?? ""
  }

  func waitForText(_ expected: String, file: StaticString = #filePath, line: UInt = #line) {
    pumpMain(until: { text.contains(expected) }, "画面: \(text.suffix(200))", file: file, line: line)
  }

  func close() {
    screen?.stop()
    screen = nil
    surface = nil
    connection.close()
  }

  private func record(_ event: HostTerminalConnection.Event) {
    if case .exited = event { textAtExit = text }
    events.append(event)
  }
}

extension TabTerminal {
  func openScreen(width: UInt32 = 1600, height: UInt32 = 1200) throws -> GhosttySurface {
    let frame = NSRect(x: 0, y: 0, width: 800, height: 600)
    let view = SurfaceView(frame: frame, terminal: self)
    let surface = try XCTUnwrap(makeSurface(in: view))
    ghostty_surface_set_size(surface.ptr, width, height)
    return surface
  }
}

extension OrbeTestCase {
  func startTerminalHost(allowedUser: uid_t = geteuid()) throws -> TestTerminalHost {
    let host = try TestTerminalHost(allowedUser: allowedUser)
    addTeardownBlock { host.stop() }
    return host
  }

  func connectedScreen(_ descriptor: Int32) -> ConnectedScreen {
    let screen = ConnectedScreen(descriptor)
    addTeardownBlock { screen.close() }
    return screen
  }

  func relay(
    to host: TestTerminalHost, commit: String?, breaksSnapshots: Bool = false
  ) throws -> HostRelay {
    let relay = try HostRelay(to: host, commit: commit, breaksSnapshots: breaksSnapshots)
    addTeardownBlock { relay.close() }
    return relay
  }
}
