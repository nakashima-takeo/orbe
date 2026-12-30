import AppKit
import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class LeavingTerminalTests: OrbeTestCase {
  private func connectedTerminals(
    at stateDirectory: URL = TestScratch.caseDir
  ) throws -> (host: FakeTerminalHost, terminals: HostTerminals) {
    let host = try FakeTerminalHost(at: stateDirectory)
    addTeardownBlock { host.stop() }
    let link = TerminalHostLink(host.paths) { _ throws(TerminalHostLink.ConnectFailure) in
      throw .notBundled
    }
    return (host, HostTerminals(host.paths, link: link, hostState: .connected))
  }

  private func reopen(_ id: Int, in terminals: HostTerminals) -> any TabTerminal {
    let terminal = terminals.makeTerminal(for: id)
    addTeardownBlock { terminal.close() }
    terminal.reconnect(
      to: RunningTerminal(id: TerminalID(id), title: nil, workingDirectory: "/usr", kept: nil))
    return terminal
  }

  private func show(_ terminal: any TabTerminal) throws -> GhosttySurface {
    let frame = NSRect(x: 0, y: 0, width: 800, height: 600)
    return try XCTUnwrap(terminal.makeSurface(in: SurfaceView(frame: frame, terminal: terminal)))
  }

  func testReportsArrivingAsTheTerminalsAreLeftAreNeitherAppliedNorAnswered() throws {
    let (host, terminals) = try connectedTerminals()
    var applied: [String] = []
    // 離れる処理は、画面があれば surface の入力を書き終えるのを待ってから、無ければすぐに、接続を閉じる。
    let names = ["画面の無い端末", "画面のある端末"]
    let made = names.enumerated().map { index, name in
      let terminal = reopen(index + 1, in: terminals)
      terminal.onEvent = { if case .agentReports = $0 { applied.append(name) } }
      return terminal
    }
    _ = try show(made[1])
    pumpMain(until: { host.terminals.count == 2 }, "前提: 2 つの端末を開く")
    host.terminals.forEach { $0.send(.attached, .state(.blank)) }
    pumpMain(
      until: { host.terminals.map(\.requests.count) == [3, 4] },
      "前提: どちらも結び付き、2 つ目だけが画面を求める: \(host.requests)")
    host.terminals.forEach { $0.send(.reports([.hook(Data("{}".utf8))]), .atPrompt(true)) }
    XCTAssertTrue(sleepUntil(10) { !terminals.needsConfirmQuit }, "前提: 報告が接続に届く")
    XCTAssertEqual(applied, [], "前提: main は報告をまだ受け取っていない")

    terminals.terminals.forEach { $0.leave {} }

    pumpMain(until: { host.peers.allSatisfy(\.isClosed) }, "接続を閉じる")
    XCTAssertEqual(applied, [])
    for (name, peer) in zip(names, host.terminals) {
      XCTAssertFalse(peer.requests.contains(.reportsApplied), name)
    }
  }

  func testStoppingEverythingStopsTheHostWithoutClosingOrReopeningTheTerminals() throws {
    let (host, terminals) = try connectedTerminals()
    var (listings, losses) = (0, 0)
    terminals.onListed = { _, _ in listings += 1 }
    terminals.onLost = { _ in losses += 1 }
    terminals.start()
    pumpMain(until: { listings == 1 }, "前提: 端末ホストにつながる")
    let ended = reopen(1, in: terminals)
    let running = reopen(2, in: terminals)
    var closeRequests = 0
    for terminal in [ended, running] {
      terminal.onEvent = { if case .closeRequested = $0 { closeRequests += 1 } }
    }
    pumpMain(until: { host.terminals.count == 2 }, "前提: 2 つの端末を開く")
    host.terminals.forEach { $0.send(.attached, .state(.blank)) }
    pumpMain(until: { host.terminals.map(\.requests.count) == [3, 3] }, "前提: 結び付く")
    var answers: [String?] = []
    running.readText(scrollback: false) { answers.append($0) }
    pumpMain(until: { host.terminals[1].requests.count == 4 }, "前提: 読み取りの要求が届く")
    host.terminals[1].send(.atPrompt(true))
    let stopping = Task { await terminals.stopAll() }
    host.terminals[0].send(.exited(ShellExit(status: .code(0), runtime: .zero)), .atPrompt(true))
    XCTAssertTrue(sleepUntil(10) { !terminals.needsConfirmQuit }, "前提: 終了が接続に届く")
    XCTAssertTrue(ended.hasRunningShell, "前提: main は終了をまだ受け取っていない")

    try HarnessTestSupport.awaitResult { await stopping.value }

    XCTAssertTrue(host.requests.contains(.stopHost))
    XCTAssertEqual(answers, [nil], "待っている読み取りに答える")
    XCTAssertFalse(running.acceptsInput)
    XCTAssertEqual(
      terminals.hostState, .ended,
      "止めた後に、つなぎ直している。つなぎ直しが、状態を変えずに始まるようになったら、この確認も見直す")
    XCTAssertEqual(listings, 1)
    XCTAssertEqual(closeRequests, 0, "終わる途中で、タブを閉じている")
    XCTAssertEqual(losses, 0)
  }

  func testInputWaitingForTheShellOrTheScreenIsDiscarded() throws {
    let (host, terminals) = try connectedTerminals()
    let launched = terminals.makeTerminal(for: 2)
    addTeardownBlock { launched.close() }
    let surfaces = [try show(reopen(1, in: terminals)), try show(launched)]
    launched.start(TerminalLaunch(cwd: "/usr", command: "/bin/cat"))
    pumpMain(until: { host.terminals.count == 2 }, "前提: 開くことと起動を頼む")
    host.terminals[0].send(.attached, .state(.blank))
    pumpMain(until: { host.terminals[0].requests.count == 4 }, "前提: 開いた端末は画面を求める")
    for surface in surfaces {
      surface.paste("waiting")
      surface.performBinding("clear_screen")
      surface.performBinding("reset")
    }

    terminals.terminals.forEach { $0.leave {} }

    pumpMain(until: { host.terminals.allSatisfy(\.isClosed) }, "接続を閉じる")
    for peer in host.terminals {
      XCTAssertEqual(peer.operations, [], "\(peer.requests)")
    }
    XCTAssertEqual(host.terminals[0].requests.last, .leave)
  }

  func testOperationsBeforeLeavingArriveInOrderAndLaterOnesDoNot() throws {
    let (host, terminals) = try connectedTerminals()
    let terminal = reopen(1, in: terminals)
    let surface = try show(terminal)
    terminal.paste("held")
    pumpMain(until: { host.terminals.count == 1 }, "前提: 端末を開く")
    let peer = host.terminals[0]
    peer.send(.attached, .state(.blank), .screenEnd)
    pumpMain(until: { peer.input == "held" }, "前提: 画面が戻り、待たせた入力が届く")
    XCTAssertTrue(
      peer.requests.contains(.requestScreen(size: nil, encoding: .vt)), "前提: 画面に大きさが無い")

    terminal.paste("before")
    surface.performBinding("clear_screen")
    terminal.paste("last")
    terminals.terminals.forEach { $0.leave {} }
    terminal.paste("after")
    surface.performBinding("clear_screen")

    pumpMain(until: { peer.isClosed }, "接続を閉じる")
    XCTAssertEqual(peer.operations, ["held", "before", "clear", "last"])
    XCTAssertEqual(peer.requests.last, .leave)
  }

  func testLeavingWaitsUntilEveryConnectionHasSentEverything() throws {
    // 送信用のバッファーに収まらない量にすると、相手が受け取るまで送り終わらない。
    let values = (0..<4).map { Data(repeating: $0, count: ScreenMessage.keptLimit) }
    let sent = values.map(ScreenMessage.keep)
    for lastReceiver in 0...1 {
      let directory = TestScratch.caseDir.appendingPathComponent("\(lastReceiver)")
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let (host, terminals) = try connectedTerminals(at: directory)
      let made = [reopen(1, in: terminals), reopen(2, in: terminals)]
      pumpMain(until: { host.terminals.count == 2 }, "前提: 2 つの端末を開く")
      let (left, closed) = (host.terminals[0], host.terminals[1])
      host.terminals.forEach { $0.send(.attached) }
      pumpMain(until: { host.terminals.map(\.requests.count) == [3, 3] }, "前提: 結び付く")
      host.terminals.forEach { $0.suspendReceiving() }
      made.forEach { terminal in values.forEach { terminal.keep($0) } }
      made[1].close()

      var hasLeft = false
      Task {
        await terminals.leaveAll()
        hasLeft = true
      }

      for receiver in [1 - lastReceiver, lastReceiver] {
        XCTAssertTrue(holds(for: 0.1) { !hasLeft }, "送り終える前に、離れ終わっている")
        host.terminals[receiver].resumeReceiving()
        pumpMain(until: { host.terminals[receiver].isClosed }, "接続を閉じる")
      }
      pumpMain(until: { hasLeft }, "離れ終わる")
      XCTAssertEqual(Array(left.requests.dropFirst(3)), sent, "残す端末に届くもの")
      XCTAssertEqual(Array(closed.requests.dropFirst(3)), sent + [.stop], "閉じた端末に届くもの")
    }
  }

  func testLeavingEndsWithoutReconnectingWhenTheHostCrashesMeanwhile() throws {
    let (host, terminals) = try connectedTerminals()
    var (listings, losses) = (0, 0)
    terminals.onListed = { _, _ in listings += 1 }
    terminals.onLost = { _ in losses += 1 }
    terminals.start()
    pumpMain(until: { listings == 1 }, "前提: 端末ホストにつながる")
    let terminal = reopen(1, in: terminals)
    pumpMain(until: { host.terminals.count == 1 }, "前提: 端末を開く")
    let peer = host.terminals[0]
    peer.send(.attached)
    pumpMain(until: { peer.requests.count == 3 }, "前提: 結び付く")
    peer.suspendReceiving()
    defer { peer.resumeReceiving() }
    for _ in 1...4 { terminal.keep(Data(count: ScreenMessage.keptLimit)) }
    var hasLeft = false
    Task {
      await terminals.leaveAll()
      hasLeft = true
    }
    // 画面の無い端末は、離れ始めるのと同じ処理の中で、送り終えるのを待ち始める。
    pumpMain(until: { terminals.hostState == .ended }, "前提: 離れ始める")
    XCTAssertFalse(hasLeft, "前提: 端末ホストが受け取るのを待っている")
    pumpMain(until: { host.peers[0].isClosed }, "端末ホストが落ちたことを知る接続を閉じる")

    host.crash()

    pumpMain(until: { hasLeft }, "端末ホストが落ちても、離れ終わる")
    XCTAssertEqual(
      terminals.hostState, .ended,
      "離れた後に、つなぎ直している。つなぎ直しが、状態を変えずに始まるようになったら、この確認も見直す")
    XCTAssertEqual(listings, 1)
    XCTAssertEqual(losses, 0)
  }

  func testLeavingEndsEvenIfTheScreenIsStopped() throws {
    let (_, terminals) = try connectedTerminals()
    let orders: [(name: String, stopsFirst: Bool)] = [("止めた後", true), ("入力を渡し終える前", false)]
    for (index, (name, stopsFirst)) in orders.enumerated() {
      _ = try show(reopen(index + 1, in: terminals))
      let terminal = try XCTUnwrap(terminals.terminals.last)
      let count = LockedBox(0)

      if stopsFirst { terminal.freeze() }
      terminal.leave { count.mutate { $0 += 1 } }
      if stopsFirst { XCTAssertEqual(count.get(), 1, "\(name): surface の知らせを待っている") }
      terminal.close()

      pumpMain(until: { count.get() > 0 }, "\(name): 離れ終わる")
      nextTurn()
      XCTAssertEqual(count.get(), 1, name)
    }
  }

  func testAClosedTerminalIsHandedToAConnectionThatReceivesNoOutput() throws {
    let (host, terminals) = try connectedTerminals()
    let terminal = reopen(1, in: terminals)
    _ = try show(terminal)
    pumpMain(until: { host.terminals.count == 1 }, "前提: 端末を開く")
    let shown = host.terminals[0]
    shown.send(.attached, .state(.blank))
    pumpMain(until: { shown.requests.count == 4 }, "前提: 画面を求める: \(shown.requests)")

    terminal.close()

    pumpMain(until: { host.terminals.count == 2 }, "別の接続で開き直す")
    let hidden = host.terminals[1]
    hidden.send(.attached)
    pumpMain(until: { hidden.requests.count == 4 }, "\(hidden.requests)")
    XCTAssertEqual(
      hidden.requests,
      [.open(TerminalID(1)), .apply(terminals.settings.whileRunning), .setVisible(false), .stop])
    pumpMain(until: { shown.requests.last == .stop }, "引き継ぐ前の接続でも止める")
    shown.close()
    XCTAssertTrue(holds(for: 0.3) { host.terminals.count == 2 }, "引き継いだ接続を奪い返している")
    XCTAssertFalse(hidden.isClosed, "シェルが終わる前に閉じている")
  }
}

extension FakeHostPeer {
  fileprivate var operations: [String] {
    requests.compactMap { request in
      switch request {
      case .input(let bytes) where !bytes.isEmpty, .paste(let bytes):
        String(bytes: bytes, encoding: .utf8)
      case .clear: "clear"
      case .reset: "reset"
      default: nil
      }
    }
  }
}
