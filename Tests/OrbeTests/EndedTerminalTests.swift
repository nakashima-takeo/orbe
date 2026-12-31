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
    let host = try ScreenRequestCountingHost()
    let terminal = try reconnectedTerminal(in: try terminals(on: host), to: host)
    host.send(.attached, .exited(Self.exit))
    pumpMain(until: { !terminal.acceptsInput }, "前提: シェルの終了が届く")
    var answers: [String?] = []
    terminal.readText(scrollback: true) { answers.append($0) }
    nextTurn()
    XCTAssertEqual(answers, [], "前提: 端末ホストの答えを待っている")

    host.close()

    pumpMain(until: { !answers.isEmpty }, "待っている読み取りに答える")
    terminal.readText(scrollback: true) { answers.append($0) }
    XCTAssertEqual(answers, ["", ""], "待っている読み取りにも、後から来た読み取りにも、空の文字列で答える")
  }

  func testReadingATerminalOpenedJustAsItEndsIsAnsweredWithItsLastScreen() throws {
    let host = try ScreenRequestCountingHost()
    let terminals = try terminals(on: host)
    let terminal = try reconnectedTerminal(in: terminals, to: host)
    host.onScreenRequest = { [unowned host] _ in
      host.send(Self.state, .output(Array("LAST".utf8)), .screenEnd)
      host.close()
    }
    host.send(.attached, Self.state)
    pumpMain(until: { terminals.needsConfirmQuit }, "前提: つながる")
    var answers: [String?] = []
    terminal.readText(scrollback: true) { answers.append($0) }
    host.send(.exited(Self.exit), .atPrompt(true))
    XCTAssertTrue(sleepUntil(10) { !terminals.needsConfirmQuit }, "前提: 終了が接続に届く")
    XCTAssertTrue(terminal.acceptsInput, "前提: main は終了をまだ受け取っていない")

    let surface = try terminal.openScreen()

    pumpMain(until: { !answers.isEmpty }, "待っている読み取りに答える")
    XCTAssertTrue(answers.first??.contains("LAST") == true, "答え: \(answers)")
    XCTAssertTrue(surface.readText(scrollback: true)?.contains("LAST") == true, "最後の画面を表示する")
  }

  func testATerminalKeptWithoutAScreenShowsItsLastScreenAfterTheSettingIsTurnedOff() throws {
    let host = try ScreenRequestCountingHost()
    let terminals = try terminals(on: host)
    let terminal = try reconnectedTerminal(in: terminals, to: host)
    var (closeRequests, stays) = (0, 0)
    terminal.onEvent = {
      if case .closeRequested = $0 { closeRequests += 1 }
      if case .exitedStayingOpen = $0 { stays += 1 }
    }
    host.onScreenRequest = { [unowned host] _ in
      host.send(Self.state, .output(Array("LAST".utf8)), .screenEnd)
      host.close()
    }
    host.send(.attached, Self.state, .exited(Self.exit))
    pumpMain(until: { stays == 1 }, "前提: 画面の部品が無いまま終わったタブを残す")
    try useUserConfig("wait-after-command = false")
    XCTAssertFalse(terminals.settings.staysOpenAfterExit, "前提: 設定が変わっている")

    let surface = try terminal.openScreen()
    var hasShownExit = false
    let report = surface.onEvent
    surface.onEvent = {
      report?($0)
      if case .exitedStayingOpen = $0 { hasShownExit = true }
    }

    pumpMain(
      until: { surface.readText(scrollback: true)?.contains("LAST") == true }, "最後の画面を表示する")
    // surface は、終わったことを、画面を残すか閉じるかのどちらか一方だけで知らせる。
    pumpMain(until: { hasShownExit || closeRequests > 0 }, "surface が終わったことを知らせる")
    XCTAssertEqual(closeRequests, 0, "開いたタブが閉じる")
    XCTAssertEqual(stays, 1, "終わったことを、開いたときにも知らせている")
  }

  func testATerminalEndingWithoutAScreenStaysOnlyWhenItEndedAsSoonAsItStarted() throws {
    for (milliseconds, stays) in [(100, true), (101, false)] {
      let host = try ScreenRequestCountingHost(named: "\(milliseconds)")
      let terminals = try terminals(on: host)
      try useUserConfig("abnormal-command-exit-runtime = 100")
      let terminal = try reconnectedTerminal(in: terminals, to: host)
      var staying: [Bool] = []
      terminal.onEvent = {
        if case .closeRequested = $0 { staying.append(false) }
        if case .exitedStayingOpen = $0 { staying.append(true) }
      }

      host.send(
        .attached, Self.state,
        .exited(ShellExit(status: .code(0), runtime: .milliseconds(milliseconds))))

      pumpMain(until: { !staying.isEmpty }, "シェルの終了が届く")
      XCTAssertEqual(staying, [stays], "\(milliseconds) ミリ秒で終わる")
    }
  }

  func testTheEndWaitsForTheScreenRequestedAgain() throws {
    let host = try ScreenRequestCountingHost()
    let connection = HostTerminalConnection()
    defer { connection.close() }
    let shown = LockedBox<[String]>([])
    let hasRequestedAgain = LockedBox(false)
    let hadEndedAtTheScreen = LockedBox(false)
    connection.startScreen { message in
      switch message {
      case .attached: connection.requestScreen(size: HostedShell.size)
      case .output(let bytes):
        shown.mutate { $0.append(String(bytes: bytes, encoding: .utf8) ?? "") }
      case .screenEnd where !hasRequestedAgain.get():
        hasRequestedAgain.set(true)
        connection.requestScreen(size: HostedShell.size, as: .vt)
      case .screenEnd: hadEndedAtTheScreen.set(connection.hasShellEnded)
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
    XCTAssertTrue(hadEndedAtTheScreen.get(), "画面が戻った時点で、シェルが終わったことが分からない")
  }

  private func terminals(on host: ScreenRequestCountingHost) throws -> HostTerminals {
    try useUserConfig("wait-after-command = true")
    let link = MainActor.assumeIsolated {
      TerminalHostLink(host.paths) { _ throws(TerminalHostLink.ConnectFailure) in
        throw .notBundled
      }
    }
    return HostTerminals(host.paths, link: link, hostState: .connected)
  }

  private func reconnectedTerminal(
    in terminals: HostTerminals, to host: ScreenRequestCountingHost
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

private final class ScreenRequestCountingHost {
  let paths: TerminalHostPaths
  var onScreenRequest: ((_ count: Int) -> Void)?
  private let listener: Int32
  private var connection: FramedConnection?
  private var screenRequestCount = 0

  init(named name: String = "host") throws {
    let directory = TestScratch.caseDir.appendingPathComponent(name)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    paths = TerminalHostPaths(stateDirectory: directory)
    listener = try UnixSocket.listen(at: paths.socket)
  }

  deinit {
    connection?.close()
    Darwin.close(listener)
  }

  func accept() throws {
    let connection = FramedConnection(
      descriptor: try UnixSocket.accept(from: listener), receiveQueue: .main,
      sendQueue: DispatchQueue(label: "dev.orbe.tests.screen-request-counting-host.send"))
    self.connection = connection
    connection.begin(
      onFrame: { [weak self] frame in
        if case .requestScreen = ScreenMessage(frame) { self?.receiveScreenRequest() }
      }, onClose: {})
  }

  func send(_ messages: HostMessage...) { connection?.send(messages.flatMap(\.frames)) }
  func close() { connection?.close() }

  private func receiveScreenRequest() {
    screenRequestCount += 1
    onScreenRequest?(screenRequestCount)
  }
}
