import AppKit
import Darwin
import OrbePaths
import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

final class EndedTerminalTests: OrbeTestCase {
  private static let exit = ShellExit(status: .code(0), runtime: .seconds(1))
  private static let state = HostMessage.state(
    TerminalState(
      title: nil, workingDirectory: "/tmp", isReadingPassword: false, isAtPrompt: false))

  func testReadingATerminalThatEndedWithoutAScreenIsAnsweredAfterItsConnectionIsLost() throws {
    let host = try FakeTerminalHost()
    let terminal = try reconnectedTerminal(in: try terminals(on: host), to: host)
    host.send(.attached, .exited(Self.exit))
    pumpMain(until: { !terminal.acceptsInput }, "前提: シェルの終了が届く")
    var answers: [String] = []
    terminal.readText(scrollback: true) { answers.append($0) }
    nextTurn()
    XCTAssertEqual(answers, [], "前提: 端末ホストの答えを待っている")

    host.close()

    pumpMain(until: { !answers.isEmpty }, "待っている読み取りに答える")
    terminal.readText(scrollback: true) { answers.append($0) }
    XCTAssertEqual(answers, ["", ""], "待っている読み取りにも、後から来た読み取りにも、空の文字列で答える")
  }

  func testReadingATerminalOpenedJustAsItEndsIsAnsweredWithItsLastScreen() throws {
    let host = try FakeTerminalHost()
    let terminals = try terminals(on: host)
    let terminal = try reconnectedTerminal(in: terminals, to: host)
    host.onScreenRequest = { [unowned host] _ in
      host.send(Self.state, .output(Array("LAST".utf8)), .screenEnd)
      host.close()
    }
    host.send(.attached, Self.state)
    pumpMain(until: { terminals.needsConfirmQuit }, "前提: つながる")
    var answers: [String] = []
    terminal.readText(scrollback: true) { answers.append($0) }
    host.send(.exited(Self.exit), .atPrompt(true))
    XCTAssertTrue(sleepUntil(10) { !terminals.needsConfirmQuit }, "前提: 終了が接続に届く")
    XCTAssertTrue(terminal.acceptsInput, "前提: main は終了をまだ受け取っていない")

    let view = SurfaceView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), terminal: terminal)
    let surface = try XCTUnwrap(terminal.makeSurface(in: view))

    pumpMain(until: { !answers.isEmpty }, "待っている読み取りに答える")
    XCTAssertTrue(answers.first?.contains("LAST") == true, "答え: \(answers)")
    XCTAssertTrue(surface.readText(scrollback: true)?.contains("LAST") == true, "最後の画面を表示する")
  }

  func testReportsArrivingAsTheTerminalIsLeftAreNeitherAppliedNorAnswered() throws {
    // 離れる処理は、画面があれば surface の入力を書き終えるのを待ってから、無ければすぐに、接続を閉じる。
    for (name, showsScreen) in [("画面の無い端末", false), ("画面のある端末", true)] {
      let host = try FakeTerminalHost()
      let terminals = try terminals(on: host)
      let terminal = try reconnectedTerminal(in: terminals, to: host)
      var applied: [[Data]] = []
      terminal.onEvent = { if case .agentReports(let reports) = $0 { applied.append(reports) } }
      host.send(.attached, Self.state)
      let view = SurfaceView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), terminal: terminal)
      if showsScreen {
        XCTAssertNotNil(terminal.makeSurface(in: view))
        pumpMain(until: { host.screenRequestCount == 1 }, "前提: 画面を求める")
      }
      host.send(.reports([Data("{}".utf8)]), .atPrompt(true))
      XCTAssertTrue(sleepUntil(10) { !terminals.needsConfirmQuit }, "前提: 報告が接続に届く")

      terminals.terminals.forEach { $0.leave {} }

      pumpMain(until: { host.isClosed }, "接続を閉じる")
      XCTAssertEqual(applied, [], name)
      XCTAssertFalse(host.requests.contains(.reportsApplied), name)
    }
  }

  func testTheEndWaitsForTheScreenRequestedAgain() throws {
    let host = try FakeTerminalHost()
    let connection = HostTerminalConnection()
    defer { connection.close() }
    let shown = LockedBox<[String]>([])
    let hasRequestedAgain = LockedBox(false)
    connection.startScreen { message in
      switch message {
      case .attached: connection.requestScreen(size: nil)
      case .output(let bytes):
        shown.mutate { $0.append(String(bytes: bytes, encoding: .utf8) ?? "") }
      case .screenEnd where !hasRequestedAgain.get():
        hasRequestedAgain.set(true)
        connection.requestScreen(size: nil, as: .vt)
      case .exited: shown.mutate { $0.append("終了") }
      default: break
      }
    }
    host.onScreenRequest = { [unowned host] count in
      if count == 1 {
        host.send(Self.state, .output(Array("最初".utf8)), .screenEnd, .exited(Self.exit))
      } else {
        host.send(Self.state, .output(Array("求め直し".utf8)), .screenEnd)
      }
    }
    connection.open(
      TerminalID(1), settings: HostedShell.settings(.dark), isVisible: true,
      over: try UnixSocket.connect(to: host.paths.socket))
    try host.accept()

    host.send(.attached)

    pumpMain(until: { shown.get().count == 3 }, "届いたもの: \(shown.get())")
    XCTAssertEqual(shown.get(), ["最初", "求め直し", "終了"])
  }

  private func terminals(on host: FakeTerminalHost) throws -> HostTerminals {
    try useUserConfig("wait-after-command = true")
    let link = MainActor.assumeIsolated {
      TerminalHostLink(host.paths) { _ throws(TerminalHostLink.ConnectFailure) in
        throw .notBundled
      }
    }
    return HostTerminals(host.paths, link: link, hostState: .connected)
  }

  private func reconnectedTerminal(
    in terminals: HostTerminals, to host: FakeTerminalHost
  ) throws -> any TabTerminal {
    let terminal = terminals.makeTerminal(for: 1)
    addTeardownBlock { terminal.close() }
    terminal.reconnect(
      to: RunningTerminal(id: TerminalID(1), title: nil, workingDirectory: "/tmp", kept: nil))
    nextTurn()
    try host.accept()
    return terminal
  }
}

private final class FakeTerminalHost {
  let paths = TerminalHostPaths(stateDirectory: TestScratch.caseDir)
  var onScreenRequest: ((_ count: Int) -> Void)?
  private let listener: Int32
  private var connection: FramedConnection?
  private(set) var requests: [ScreenMessage] = []
  private(set) var screenRequestCount = 0
  private(set) var isClosed = false

  init() throws { listener = try UnixSocket.listen(at: paths.socket) }

  deinit {
    connection?.close()
    Darwin.close(listener)
    unlink(paths.socket)
  }

  func accept() throws {
    let connection = FramedConnection(
      descriptor: try UnixSocket.accept(from: listener), receiveQueue: .main,
      sendQueue: DispatchQueue(label: "dev.orbe.tests.fake-terminal-host.send"))
    self.connection = connection
    connection.begin(
      onFrame: { [weak self] frame in
        if let request = ScreenMessage(frame) { self?.receive(request) }
      }, onClose: { [weak self] in self?.isClosed = true })
  }

  func send(_ messages: HostMessage...) { connection?.send(messages.flatMap(\.frames)) }
  func close() { connection?.close() }

  private func receive(_ request: ScreenMessage) {
    requests.append(request)
    guard case .requestScreen = request else { return }
    screenRequestCount += 1
    onScreenRequest?(screenRequestCount)
  }
}
