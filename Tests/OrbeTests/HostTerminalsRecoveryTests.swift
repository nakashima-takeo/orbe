import AppKit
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
    var listings = 0
    var losses: [Bool] = []

    init(_ link: TerminalHostLink, _ terminals: HostTerminals) {
      self.link = link
      self.terminals = terminals
      terminals.onListed = { [unowned self] _ in listings += 1 }
      terminals.onLost = { [unowned self] in losses.append($0) }
    }
  }

  private func fakeHost() throws -> FakeTerminalHost {
    let host = try FakeTerminalHost()
    addTeardownBlock { host.stop() }
    return host
  }

  private func screen(
    responseLimit: DispatchTimeInterval = .seconds(10),
    launch: @escaping TerminalHostLink.Launch = { _ throws(Failure) in throw .notBundled }
  ) -> Screen {
    let paths = TerminalHostPaths(stateDirectory: TestScratch.caseDir)
    let link = TerminalHostLink(paths, launch: launch)
    return Screen(link, HostTerminals(paths, link: link, responseLimit: responseLimit))
  }

  private func connect(_ screen: Screen) {
    screen.terminals.start()
    waitUntilConnected(screen)
  }

  private func waitUntilConnected(_ screen: Screen) {
    pumpMain(until: { screen.terminals.hostState == .connected }, "\(screen.terminals.hostState)")
  }

  private func show(_ terminal: any TabTerminal) {
    let frame = NSRect(x: 0, y: 0, width: 800, height: 600)
    XCTAssertNotNil(terminal.makeSurface(in: SurfaceView(frame: frame, terminal: terminal)))
    addTeardownBlock { terminal.close() }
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

  func testAReplacedAttemptDoesNotStopTheHost() throws {
    let host = try fakeHost()
    let screen = screen()
    connect(screen)

    screen.terminals.recover(from: .notResponding(hasRunningShells: true))
    screen.link.onLost?(.crashed)
    waitUntilConnected(screen)

    XCTAssertFalse(host.requests.contains(.stopHost), "後から始めた試みがつなぐ端末ホストを止めている")
  }
}
