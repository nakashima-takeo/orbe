import AppKit
import OrbePaths
import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class HostTerminalsRecoveryTests: OrbeTestCase {
  private typealias Failure = TerminalHostLink.ConnectFailure

  private final class Screen {
    let link: TerminalHostLink
    let terminals: HostTerminals
    var remainingHosts: [Bool] = []
    var listings: Int { remainingHosts.count }
    var losses: [Bool] = []

    init(_ link: TerminalHostLink, _ terminals: HostTerminals) {
      self.link = link
      self.terminals = terminals
      terminals.onListed = { [unowned self] in remainingHosts.append($1) }
      terminals.onLost = { [unowned self] in losses.append($0) }
    }
  }

  private func fakeHost() throws -> FakeTerminalHost {
    let host = try FakeTerminalHost()
    addTeardownBlock { host.stop() }
    return host
  }

  private func screen(
    responseLimit: DispatchTimeInterval = .seconds(10), repeatLimit: Duration = .seconds(60),
    launch: @escaping TerminalHostLink.Launch = { _ throws(Failure) in throw .notBundled }
  ) -> Screen {
    let paths = TerminalHostPaths(stateDirectory: TestScratch.caseDir)
    let link = TerminalHostLink(paths, launch: launch)
    return Screen(
      link,
      HostTerminals(paths, link: link, responseLimit: responseLimit, repeatLimit: repeatLimit))
  }

  private func connect(_ screen: Screen) {
    screen.terminals.start()
    waitUntilConnected(screen)
  }

  private func waitUntilConnected(_ screen: Screen) {
    pumpMain(until: { screen.terminals.hostState == .connected }, "\(screen.terminals.hostState)")
  }

  @discardableResult
  private func show(_ terminal: any TabTerminal) -> GhosttySurface? {
    let frame = NSRect(x: 0, y: 0, width: 800, height: 600)
    let surface = terminal.makeSurface(in: SurfaceView(frame: frame, terminal: terminal))
    XCTAssertNotNil(surface)
    addTeardownBlock { terminal.close() }
    return surface
  }

  private func launchTerminal(_ id: Int, in screen: Screen) -> any TabTerminal {
    let terminal = screen.terminals.makeTerminal(for: id)
    terminal.start(TerminalLaunch(cwd: "/usr", command: "/bin/cat"))
    show(terminal)
    return terminal
  }

  func testQuittingAsksUntilTheListOfTheRemainingHostArrives() throws {
    let host = try fakeHost()
    host.answersList = false
    let screen = screen()

    screen.terminals.start()

    pumpMain(
      until: { !screen.terminals.needsConfirmQuit || host.requests.contains(.listTerminals) },
      "一覧を求める")
    XCTAssertTrue(screen.terminals.needsConfirmQuit, "一覧が届く前に、確認なしで終了できる")
    host.peers.last?.send(.terminalListEnd)
    pumpMain(until: { !screen.terminals.needsConfirmQuit }, "一覧が届くと、確認が要らなくなる")
    XCTAssertEqual(screen.terminals.hostState, .connected, "つながる前に、確認が要らなくなっている")
  }

  func testQuittingDoesNotAskWhenClosingNeverNeedsConfirmation() throws {
    try useUserConfig("confirm-close-surface = false\n")
    let host = try fakeHost()
    host.answersList = false
    let screen = screen()

    screen.terminals.start()

    pumpMain(until: { host.requests.contains(.listTerminals) }, "一覧を求める")
    XCTAssertFalse(screen.terminals.needsConfirmQuit)
  }

  func testQuittingDoesNotAskWhileTheLaunchedHostStarts() throws {
    var isLaunching = false
    var isEnding = false
    let screen = screen { _ async throws(Failure) in
      isLaunching = true
      while !isEnding { try? await Task.sleep(for: .milliseconds(5)) }
      throw .notBundled
    }

    screen.terminals.start()

    pumpMain(until: { isLaunching }, "端末ホストの起動を頼む")
    XCTAssertFalse(screen.terminals.needsConfirmQuit, "動いているシェルが無いのに、確認が要る")
    isEnding = true
    pumpMain(until: { screen.terminals.hostState == .launchFailed(.notBundled) }, "起動の失敗が届く")
  }

  func testStoppingWhileTheListIsAwaitedReachesTheHost() throws {
    let host = try fakeHost()
    let screen = screen()
    connect(screen)
    host.answersList = false
    let listing = Task { try await screen.link.connect() }
    pumpMain(
      until: { host.requests.filter { $0 == .listTerminals }.count == 2 }, "同じ接続で、一覧を求め直す")

    try HarnessTestSupport.awaitResult { await screen.link.stopHost() }

    XCTAssertTrue(host.requests.contains(.stopHost), "端末ホストを止めずに終わる")
    _ = try HarnessTestSupport.awaitResult { await listing.result }
  }

  func testReopeningAnUnresponsiveHostStopsItAndLosesOnlyTheRunningShells() throws {
    let host = try fakeHost()
    let screen = screen()
    connect(screen)
    let running = launchTerminal(1, in: screen)
    pumpMain(until: { host.terminals.count == 1 }, "起動を頼む")
    host.terminals[0].send(.attached)
    pumpMain(until: { screen.terminals.hasRunningShells }, "起動の応答が届く")
    let waiting = launchTerminal(2, in: screen)
    pumpMain(until: { host.terminals.count == 2 }, "起動を頼む")

    screen.terminals.recover(from: .notResponding(hasRunningShells: true))

    XCTAssertEqual(screen.losses, [false], "開き直しを頼んだのに、落ちたと知らせている")
    XCTAssertEqual(running.status, .lost)
    waitUntilConnected(screen)
    XCTAssertTrue(host.requests.contains(.stopHost), "応答しない端末ホストを残している")
    pumpMain(until: { host.terminals.count == 3 }, "起動の応答が無かった端末を、頼み直す")
    XCTAssertNotEqual(waiting.status, .lost)

    host.closeListingConnections()
    pumpMain(until: { screen.terminals.hostState == .stopped }, "開き直した直後に落ちると、停止にとどまる")
  }

  func testTheListTellsWhetherItsHostWasAlreadyRunning() throws {
    let launching = screen { [unowned self] _ throws(Failure) in
      do { _ = try fakeHost() } catch { throw .launchRejected(reason: "\(error)") }
      return getpid()
    }
    connect(launching)
    let next = screen()
    connect(next)

    XCTAssertEqual(launching.remainingHosts, [false])
    XCTAssertEqual(next.remainingHosts, [true])
  }

  func testInputForAnUnlistedShellIsDiscardedWhenItsHostIsReplaced() throws {
    let host = try fakeHost()
    host.answersList = false
    let screen = screen()
    screen.terminals.start()
    let terminal = screen.terminals.makeTerminal(for: 1)
    show(terminal)
    pumpMain(until: { host.requests.contains(.listTerminals) }, "前提: 一覧を待っている")
    terminal.paste("old")

    screen.terminals.recover(from: .notResponding(hasRunningShells: true))

    host.answersList = true
    waitUntilConnected(screen)
    terminal.start(TerminalLaunch(cwd: "/usr", command: "/bin/cat"))
    pumpMain(until: { host.terminals.count == 1 }, "起動を頼む")
    terminal.paste("new")
    host.terminals[0].send(.attached)
    pumpMain(until: { host.terminals[0].input.contains("new") }, "開き直した後の入力が届く")
    XCTAssertEqual(host.terminals[0].input, "new", "前のシェルに宛てた入力が、別のシェルに届く")
  }

  func testATerminalIsNoLongerShownAsDisconnectedOnceItIsAttachedAgain() throws {
    let host = try fakeHost()
    let screen = screen(responseLimit: .seconds(600))
    connect(screen)
    let terminal = launchTerminal(1, in: screen)
    pumpMain(until: { host.terminals.count == 1 }, "起動を頼む")
    host.terminals[0].send(.attached)
    pumpMain(until: { screen.terminals.hasRunningShells }, "起動の応答が届く")
    host.terminals[0].close()
    pumpMain(until: { host.terminals.count == 2 }, "つなぎ直しを頼む")
    pumpMain(until: { terminal.status == .disconnected }, "\(terminal.status)")

    host.terminals[1].send(.attached)

    pumpMain(until: { terminal.status != .disconnected }, "つなぎ直しても「切断」のまま")
    XCTAssertEqual(terminal.status, .preparing, "画面が戻るのを待っている")
  }

  func testAReplacedAttemptDoesNotStopTheHost() throws {
    let host = try fakeHost()
    let screen = screen()
    connect(screen)

    screen.terminals.recover(from: .notResponding(hasRunningShells: true))
    screen.link.onLost?(.crashed)
    waitUntilConnected(screen)

    XCTAssertFalse(host.requests.contains(.stopHost), "後から始めた試みがつなぐ端末ホストを止めている")
  }

  func testASecondCrashStopsUntilAskedWithoutRunningOldInput() throws {
    let host = try fakeHost()
    let screen = screen()
    connect(screen)
    let running = launchTerminal(1, in: screen)
    pumpMain(until: { host.terminals.count == 1 }, "起動を頼む")
    host.terminals[0].send(.attached)
    pumpMain(until: { screen.terminals.hasRunningShells }, "起動の応答が届く")

    host.crash()
    pumpMain(until: { !screen.losses.isEmpty }, "端末が失われたことが届く")
    XCTAssertEqual(running.status, .lost)
    waitUntilConnected(screen)
    let waiting = launchTerminal(2, in: screen)
    pumpMain(until: { host.terminals.count == 2 }, "開き直した端末ホストに、起動を頼む")
    waiting.paste("old\n")
    host.closeListingConnections()
    pumpMain(until: { screen.terminals.hostState == .stopped }, "続けて落ちると、停止にとどまる")

    XCTAssertEqual(waiting.status, .lost)
    XCTAssertEqual(screen.losses, [true, false])
    XCTAssertEqual(screen.listings, 2, "つないでいないのに、一覧が届いたことにしている")

    screen.terminals.recover(from: .hostStopped)
    waitUntilConnected(screen)
    let next = launchTerminal(3, in: screen)
    pumpMain(until: { host.terminals.count >= 3 }, "開き直した後の端末は、起動を頼む")
    host.terminals[2].send(.attached)
    pumpMain(until: { next.hasRunningShell }, "停止する前に頼んだ起動が、開き直した後に実行される")
    XCTAssertEqual(host.terminals.count, 3)
  }

  func testAWaitingLaunchIsNotKeptWhenTheNextHostCannotBeLaunched() throws {
    let host = try fakeHost()
    let screen = screen()
    connect(screen)
    let waiting = launchTerminal(1, in: screen)
    pumpMain(until: { host.terminals.count == 1 }, "起動を頼む")

    host.stop()
    pumpMain(until: { screen.terminals.hostState == .launchFailed(.notBundled) }, "起動の失敗が届く")

    XCTAssertEqual(waiting.status, .lost)
    XCTAssertEqual(screen.losses, [false])
  }

  func testLeavingEndsWithoutReconnectingWhenTheHostCrashesMeanwhile() throws {
    let host = try fakeHost()
    let screen = screen()
    connect(screen)
    let terminal = launchTerminal(1, in: screen)
    pumpMain(until: { host.terminals.count == 1 }, "起動を頼む")
    let peer = host.terminals[0]
    peer.send(.attached)
    pumpMain(until: { screen.terminals.hasRunningShells }, "起動の応答が届く")
    peer.suspendReceiving()
    defer { peer.resumeReceiving() }
    for _ in 1...4 { terminal.keep(Data(count: ScreenMessage.keptLimit)) }
    var hasLeft = false
    Task {
      await screen.terminals.leaveAll()
      hasLeft = true
    }
    XCTAssertTrue(holds(for: 0.1) { !hasLeft }, "前提: 端末ホストが受け取るのを待っている")

    host.crash()

    pumpMain(until: { hasLeft }, "端末ホストが落ちても、離れ終わる")
    XCTAssertTrue(holds(for: 0.3) { screen.listings == 1 }, "離れた後に、つなぎ直している")
    XCTAssertEqual(screen.losses, [])
  }

  func testInputHeldUntilTheShellEndsDoesNotCloseTheTerminal() throws {
    let host = try fakeHost()
    let screen = screen()
    connect(screen)
    let terminal = screen.terminals.makeTerminal(for: 1)
    var (closeRequests, stays) = (0, 0)
    terminal.onEvent = {
      if case .closeRequested = $0 { closeRequests += 1 }
      if case .exitedStayingOpen = $0 { stays += 1 }
    }
    terminal.reconnect(
      to: RunningTerminal(id: TerminalID(1), title: nil, workingDirectory: "/usr", kept: nil))
    let surface = try XCTUnwrap(show(terminal))
    pumpMain(until: { !host.terminals.isEmpty }, "つなぎ直しを頼む")
    let connection = try XCTUnwrap(host.terminals.first)

    terminal.press(.committedText("a"))
    connection.send(
      .attached, .state(.blank), .exited(ShellExit(status: .code(1), runtime: .zero)))
    connection.close()

    pumpMain(until: { !screen.terminals.hasRunningShells }, "シェルの終了が届く")
    pumpMain(until: { stays > 0 }, "画面を残す終了が届く")
    XCTAssertTrue(holds(for: 0.3) { closeRequests == 0 }, "待たせていたキーで、案内を見せる前に閉じている")
    surface.press(.committedText("a"))
    pumpMain(until: { closeRequests > 0 }, "終わった後に押したキーで閉じない")
    XCTAssertEqual(stays, 1)
  }

  func testACrashLongAfterTheLastOneIsReopenedAgain() throws {
    let host = try fakeHost()
    let screen = screen(repeatLimit: .zero)
    connect(screen)

    for listings in 2...3 {
      host.crash()
      pumpMain(until: { screen.listings == listings }, "\(screen.terminals.hostState)")
    }
  }

  func testOnlyCrashesCountAsRepeatedWhenTheHostAlsoEndsByItself() throws {
    let host = try fakeHost()
    let screen = screen()
    connect(screen)
    for (index, isCrash) in [false, true, false].enumerated() {
      if !isCrash { host.peers.last?.send(.ending) }
      host.peers.last?.close()
      pumpMain(
        until: { screen.listings == index + 2 }, "\(index + 1) 回目: \(screen.terminals.hostState)")
    }

    host.crash()

    pumpMain(until: { screen.terminals.hostState == .stopped }, "続けて落ちると、停止にとどまる")
  }

  func testTheResponseLimitStartsOverWhenTheTerminalIsAttached() throws {
    let host = try fakeHost()
    let screen = screen(responseLimit: .milliseconds(300))
    connect(screen)
    let terminal = screen.terminals.makeTerminal(for: 1)
    terminal.reconnect(
      to: RunningTerminal(id: TerminalID(1), title: nil, workingDirectory: "/usr", kept: nil))
    show(terminal)
    pumpMain(until: { host.terminals.count == 1 }, "つなぎ直しを頼む")
    let notResponding = TerminalStatus.notResponding(hasRunningShells: true)
    pumpMain(until: { terminal.status == notResponding }, "結び付くのを待つ期限が過ぎる")
    var changes: [TerminalStatus] = []
    terminal.onStatusChange = { [unowned terminal] in changes.append(terminal.status) }

    host.terminals[0].send(.attached)

    pumpMain(until: { changes.last == notResponding }, "画面を待つ期限が過ぎる: \(changes)")
    XCTAssertNotEqual(changes.first, notResponding, "応答が届いても「応答なし」のまま")
  }
}
