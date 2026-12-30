import AppKit
import GhosttyKit
import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class HostTerminalReadingTests: OrbeTestCase {
  func testALateAnswerIsNotTakenForTheNextRequest() throws {
    let (host, terminals) = try connectedTerminals(responseLimit: .seconds(1))
    let terminal = reopen(in: terminals)
    pumpMain(until: { host.terminals.count == 1 }, "前提: 端末を開く")
    let peer = host.terminals[0]
    peer.send(.attached, .state(.blank))
    pumpMain(until: { !terminal.isCatchingUp }, "前提: つながる")
    var answers: [String?] = []

    terminal.readText(scrollback: false) { answers.append($0) }
    pumpMain(until: { !answers.isEmpty }, "上限の時間で答える")
    XCTAssertEqual(answers, [nil])
    terminal.readText(scrollback: true) { answers.append($0) }
    pumpMain(until: { peer.requests.last == .readText(scrollback: true) }, "次の要求が届く")
    peer.send(.text(Array("late".utf8)), .textEnd, .text(Array("next".utf8)), .textEnd)

    pumpMain(until: { answers.count == 2 }, "次の要求に答える")
    XCTAssertEqual(answers.last, "next")
  }

  func testReadsRequestedBeforeTheTerminalIsAttachedAreAnsweredInOrder() throws {
    let (host, terminals) = try connectedTerminals()
    let terminal = reopen(in: terminals)
    var answers: [String] = []
    for scrollback in [true, false] {
      terminal.readText(scrollback: scrollback) { answers.append("\(scrollback) \($0 ?? "無し")") }
    }
    pumpMain(until: { host.terminals.count == 1 }, "前提: 端末を開く")
    let peer = host.terminals[0]

    peer.send(.attached, .state(.blank))

    let expected = [true, false].map { ScreenMessage.readText(scrollback: $0) }
    pumpMain(
      until: { peer.requests.filter(expected.contains) == expected }, "結び付いた後に、頼んだ順に届く")
    let text = Array("履歴".utf8)
    peer.send(
      .text(Array(text.prefix(1))), .text(Array(text.dropFirst())), .textEnd,
      .text(Array("画面".utf8)), .textEnd)
    pumpMain(until: { answers.count == 2 }, "読み取りに答える")
    XCTAssertEqual(answers, ["true 履歴", "false 画面"])
  }

  func testAReadIsAnsweredAtTheLimitWhileTheTerminalCannotBeOpened() throws {
    let (_, terminals) = try connectedTerminals(responseLimit: .milliseconds(200))
    let terminal = reopen(in: terminals)
    var answers: [String?] = []

    terminal.readText(scrollback: false) { answers.append($0) }

    pumpMain(until: { !answers.isEmpty }, "結び付かない端末の読み取りに答える")
    XCTAssertEqual(answers, [nil])
  }

  func testAReadIsAnsweredAsFailedWhenTheTerminalIsLostOrClosed() throws {
    let (host, terminals) = try connectedTerminals()
    let endings: [(name: String, end: (FakeHostPeer, HostTerminal) -> Void)] = [
      ("端末ホストを失う", { _, terminal in _ = terminal.loseHost() }),
      ("つなぎ直しを断られる", { peer, _ in peer.send(.refused(.terminalNotFound)) }),
      ("タブを閉じる", { _, terminal in terminal.close() }),
    ]
    var losses: [Bool] = []
    terminals.onLost = { losses.append($0) }
    for (index, (name, end)) in endings.enumerated() {
      _ = reopen(in: terminals)
      let terminal = try XCTUnwrap(terminals.terminals.last)
      pumpMain(until: { host.terminals.count == index + 1 }, "前提: 端末を開く")
      var answers: [String?] = []
      terminal.readText(scrollback: false) { answers.append($0) }

      end(host.terminals[index], terminal)

      pumpMain(until: { !answers.isEmpty }, "\(name): 待っている読み取りに答える")
      XCTAssertEqual(answers, [nil], name)
    }
    XCTAssertEqual(losses, [false], "つなぎ直しを断られた端末を、知らせを出さずに開き直す")
  }

  func testTheHostIsReadUntilTheScreenIsRestored() throws {
    let (host, terminals) = try connectedTerminals()
    let terminal = reopen(in: terminals)
    pumpMain(until: { host.terminals.count == 1 }, "前提: 端末を開く")
    let peer = host.terminals[0]
    peer.onRequest = { [unowned peer] request in
      switch request {
      case .readText: peer.send(.text(Array("host".utf8)), .textEnd)
      default: break
      }
    }
    peer.send(.attached, .state(.blank))
    XCTAssertEqual(read(terminal), "host", "画面の部品が無い")
    _ = try terminal.openScreen()
    pumpMain(until: { peer.requests.contains(where: \.isScreenRequest) }, "画面を求める")
    XCTAssertEqual(read(terminal), "host", "画面が戻っていない")

    peer.send(.state(.blank), .output(Array("shown".utf8)), .screenEnd)

    pumpMain(until: { read(terminal)?.contains("shown") == true }, "画面が戻ると、画面の部品から読む")
  }

  func testTheLatestScreenIsReadWhileTheHistoryIsScrolledBack() throws {
    let (host, terminals) = try connectedTerminals()
    let terminal = reopen(in: terminals)
    pumpMain(until: { host.terminals.count == 1 }, "前提: 端末を開く")
    let surface = try terminal.openScreen()
    let pointer = try XCTUnwrap(surface.ptr)
    let peer = host.terminals[0]
    peer.send(.attached, .state(.blank))
    pumpMain(until: { peer.requests.contains(where: \.isScreenRequest) }, "前提: 画面を求める")
    let lines = "oldest\r\n" + String(repeating: "line\r\n", count: 500) + "latest"
    peer.send(.state(.blank), .output(Array(lines.utf8)), .screenEnd)
    pumpMain(until: { surface.readText(scrollback: true)?.contains("latest") == true }, "画面が戻る")

    surface.performBinding("scroll_to_top")

    pumpMain(
      until: {
        ghosttyText(of: pointer, in: GHOSTTY_POINT_VIEWPORT)?.contains("oldest") == true
      }, "前提: 履歴の先頭を表示する")
    let text = surface.readText(scrollback: false)
    XCTAssertEqual(text?.contains("latest"), true, text ?? "")
    XCTAssertEqual(text?.contains("oldest"), false, text ?? "")
  }

  private func read(_ terminal: any TabTerminal) -> String? {
    var answer: String??
    terminal.readText(scrollback: true) { answer = $0 }
    pumpMain(until: { answer != nil }, "読み取りに答える")
    return answer ?? nil
  }

  func testOnlyTheLastSizeIsUsedWhenTheConnectionIsMadeAgain() throws {
    let connection = HostTerminalConnection()
    defer { connection.close() }
    var events: [HostTerminalConnection.Event] = []
    connection.onEvent = { events.append($0) }
    let screen = HostScreen(connection, staysOpenAfterExit: false)
    defer { screen.stop() }
    let view = SurfaceView(frame: .zero, terminal: TabTerminalFake())
    let surface = GhosttySurface(screen, inputs: TerminalInputQueue(connection), in: view)
    screen.start(try XCTUnwrap(surface))
    screen.resize(HostedShell.size)
    let (first, cut) = connectedPair()
    open(connection, over: first)
    cut.send(.attached, .state(.blank), .screenEnd)
    pumpMain(
      until: { cut.requests.contains(.requestScreen(size: HostedShell.size, encoding: .vt)) },
      "画面を求める")
    cut.close()
    pumpMain(until: { events.last == .disconnected }, "接続が切れる")

    screen.awaitAttach()
    let (second, host) = connectedPair()
    open(connection, over: second)
    let sizes = [80, 100, 120].map {
      TerminalSize(columns: $0, rows: 24, cellWidth: 8, cellHeight: 16)
    }
    sizes.forEach(screen.resize)
    host.send(.attached)

    pumpMain(until: { host.requests.count == 4 }, "\(host.requests)")
    XCTAssertEqual(host.requests.last, .requestScreen(size: sizes[2], encoding: .vt))
  }

  private func open(_ connection: HostTerminalConnection, over descriptor: Int32) {
    connection.open(
      TerminalID(1), settings: HostedShell.settings(.dark), isVisible: true, over: descriptor)
  }

  func testALaunchAnEndingHostDidNotTakeIsAskedForAgain() throws {
    let (host, terminals) = try connectedTerminals()
    let terminal = launch(in: terminals)
    terminal.paste("typed")
    let answers: [(name: String, answer: (FakeHostPeer) -> Void)] = [
      ("終わる途中の端末ホストが断る", { $0.send(.refused(.launchFailed(errno: ECANCELED))) }),
      ("応答の前に切れる", { $0.close() }),
    ]
    for (index, (name, answer)) in answers.enumerated() {
      pumpMain(until: { host.terminals.count == index + 1 }, "前提: 起動を頼む")

      answer(try XCTUnwrap(host.terminals.last))

      pumpMain(until: { host.terminals.count == index + 2 }, "\(name): 起動を頼み直す")
    }
    let peer = try XCTUnwrap(host.terminals.last)
    peer.send(.attached)
    pumpMain(until: { peer.input == "typed" }, "待たせた入力が、起動した端末に届く")
    XCTAssertTrue(terminal.hasRunningShell)
    XCTAssertEqual(host.terminals.map(\.input), ["", "", "typed"])

    let missing = launch(2, in: terminals)
    pumpMain(until: { host.terminals.count == 4 }, "前提: 起動を頼む")
    let refusal = Refusal.launchFailed(errno: ENOENT)
    try XCTUnwrap(host.terminals.last).send(.refused(refusal))
    let failed = TerminalStatus.launchFailed(.rejected(reason: refusal.reason))
    pumpMain(until: { missing.status == failed }, "ほかの理由では、起動の失敗になる: \(missing.status)")
  }

  func testANumberThatStaysInUseFailsOnlyItsTerminalAtTheLimit() throws {
    let (host, terminals) = try connectedTerminals(responseLimit: .milliseconds(300))
    let terminal = launch(in: terminals)
    let view = SurfaceView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), terminal: terminal)
    view.attachSurface()
    XCTAssertNotNil(view.surface)

    refuseUntilTheLimit(terminal, on: host)

    pumpMain(until: { view.surface == nil }, "surface を破棄する")
    XCTAssertEqual(terminals.hostState, .connected)
  }

  func testANumberThatStaysInUseFailsATerminalWithoutAScreenAtTheLimit() throws {
    let (host, terminals) = try connectedTerminals(responseLimit: .milliseconds(300))

    refuseUntilTheLimit(launch(in: terminals), on: host)

    XCTAssertEqual(terminals.hostState, .connected)
  }

  private func refuseUntilTheLimit(_ terminal: any TabTerminal, on host: FakeTerminalHost) {
    var refused = 0
    pumpMain(
      until: {
        for peer in host.terminals.dropFirst(refused) where !peer.requests.isEmpty {
          peer.send(.refused(.idInUse))
          refused += 1
        }
        return terminal.status == .launchFailed(.rejected(reason: Refusal.idInUse.reason))
      }, "上限の時間で起動失敗になる: \(terminal.status)")
    XCTAssertGreaterThan(refused, 1, "番号が空くのを待たずに失敗している")
    pumpMain(until: { host.terminals.allSatisfy(\.isClosed) }, "断られた接続を閉じる")
  }

  private func connectedTerminals(
    responseLimit: DispatchTimeInterval = .seconds(10)
  ) throws -> (host: FakeTerminalHost, terminals: HostTerminals) {
    let host = try FakeTerminalHost()
    addTeardownBlock { host.stop() }
    let link = TerminalHostLink(host.paths) { _ throws(TerminalHostLink.ConnectFailure) in
      throw .notBundled
    }
    return (
      host,
      HostTerminals(
        host.paths, link: link, hostState: .connected, responseLimit: responseLimit)
    )
  }

  private func launch(_ id: Int = 1, in terminals: HostTerminals) -> any TabTerminal {
    let terminal = terminals.makeTerminal(for: id)
    addTeardownBlock { terminal.close() }
    terminal.start(TerminalLaunch(cwd: "/usr", command: "/bin/cat"))
    return terminal
  }

  private func reopen(in terminals: HostTerminals) -> any TabTerminal {
    let terminal = terminals.makeTerminal(for: 1)
    addTeardownBlock { terminal.close() }
    terminal.reconnect(
      to: RunningTerminal(id: TerminalID(1), title: nil, workingDirectory: "/usr", kept: nil))
    return terminal
  }
}
