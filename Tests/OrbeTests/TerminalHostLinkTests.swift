import OrbePaths
import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class TerminalHostLinkTests: OrbeTestCase {
  private typealias Failure = TerminalHostLink.ConnectFailure

  private final class Screen {
    var link: TerminalHostLink!
    var hosts: [HostProcess] = []
    var losses: [TerminalHostLink.HostEnd] = []
    var stuckHost: Process?
  }

  func testScreensStartingTogetherShareOneHostAndTheWaitingHostTakesOverAfterACrash() throws {
    let screens = [screen(), screen()]

    try connect(screens)
    XCTAssertEqual(screens.map(\.hosts.count), [1, 1], "それぞれが頼んだ起動")
    let running = try runningHost()
    let crashed = try XCTUnwrap(screens.firstIndex { $0.hosts[0].id == running })
    screens[crashed].hosts[0].signal(SIGKILL)
    pumpMain(
      until: { screens.map(\.losses) == [[.crashed], [.crashed]] }, timeout: HostProcess.timeout,
      "落ちたことが、両方の画面側に届く")

    let other = screens[1 - crashed]
    try connect([other])
    try connect([screens[crashed]])
    XCTAssertEqual(try runningHost(), other.hosts[0].id, "待っていた端末ホストが引き継ぐ")
    XCTAssertEqual(screens.map(\.hosts.count), [1, 1], "落ちた後に頼んだ起動")

    try stopHost(other)
    pumpMain(
      until: { screens[crashed].losses.count == 2 }, timeout: HostProcess.timeout,
      "終わったことが、頼んでいない画面側に届く")
    XCTAssertEqual(screens[crashed].losses, [.crashed, .quit])
    XCTAssertEqual(other.losses, [.crashed], "頼んだ終了を、落ちたこととして伝えた")
  }

  func testConnectingReturnsTheRunningTerminalsInTheOrderOfTheirNumbers() throws {
    let host = try startTerminalHost()
    let ids = (0..<4).map { _ in host.newID() }
    let ending = try host.peer()
    for id in ids.reversed() {
      let peer = id == ids[1] ? ending : try host.peer()
      peer.send(.launch(.sh("read line"), as: id))
      pumpMain(until: { peer.isAttached }, "起動する")
    }
    ending.type("\n")
    pumpMain(until: { !ending.exits.isEmpty }, "前提: 1 つが終わる")
    let link = TerminalHostLink(paths) { _ throws(Failure) in throw .notBundled }

    let running = try HarnessTestSupport.awaitResult { try await link.connect() }

    XCTAssertEqual(running.map(\.id), [ids[0], ids[2], ids[3]])
  }

  func testAHostStuckBeforeListeningIsReportedAndReplacedOnceItIsEnded() throws {
    let screen = screen(answerLimit: .milliseconds(200))
    var isUnresponsive = false
    screen.link.onUnresponsiveChange = { isUnresponsive = $0 }
    let stuck = try processThatNeverListens()
    screen.stuckHost = stuck
    let connecting = Task { @MainActor in try await screen.link.connect() }
    pumpMain(until: { isUnresponsive }, timeout: HostProcess.timeout, "応答が無いことが届く")

    try stopHost(screen)

    stuck.waitUntilExit()
    XCTAssertEqual(stuck.terminationStatus, SIGKILL)
    _ = try HarnessTestSupport.awaitResult { await connecting.result }
    try connect([screen])
    XCTAssertEqual(screen.hosts.count, 1)
    XCTAssertEqual(try runningHost(), screen.hosts[0].id)
  }

  func testStoppingWhileTheHostIsBeingLaunchedAlsoEndsThatHost() throws {
    let host = try processThatNeverListens()
    var isLaunching = false
    var answers = false
    let link = TerminalHostLink(paths) { _ async throws(Failure) in
      isLaunching = true
      while !answers { try? await Task.sleep(for: .milliseconds(5)) }
      return host.processIdentifier
    }
    let connecting = Task { @MainActor in try await link.connect() }
    pumpMain(until: { isLaunching }, "端末ホストの起動を頼む")
    var hasStopped = false
    Task {
      await link.stopHost()
      hasStopped = true
    }
    XCTAssertTrue(holds(for: 0.1) { !hasStopped }, "起動の途中の端末ホストを残して、止め終わっている")

    answers = true

    pumpMain(until: { hasStopped }, "止め終わる")
    host.waitUntilExit()
    XCTAssertEqual(host.terminationStatus, SIGKILL)
    _ = try HarnessTestSupport.awaitResult { await connecting.result }
  }

  func testLeavingEndsTheAttemptAndTheWatchWithoutStoppingTheHost() throws {
    let host = try FakeTerminalHost()
    addTeardownBlock { host.stop() }
    let link = TerminalHostLink(host.paths) { _ throws(Failure) in throw .notBundled }
    var losses = 0
    link.onLost = { _ in losses += 1 }
    _ = try HarnessTestSupport.awaitResult { try await link.connect() }
    host.answersList = false
    let attempt = Task { @MainActor in try await link.connect() }
    pumpMain(until: { host.requests.count == 2 }, "前提: 一覧を待っている")

    link.leave()

    pumpMain(until: { host.peers.allSatisfy(\.isClosed) }, "接続を閉じる")
    XCTAssertThrowsError(try HarnessTestSupport.awaitResult { try await attempt.value })
    XCTAssertFalse(host.requests.contains(.stopHost))
    XCTAssertEqual(losses, 0)
  }

  func testAHostWhoseSocketIsGoneIsStoppedOverTheConnectionAwaitingItsAnswer() throws {
    let host = try FakeTerminalHost()
    addTeardownBlock { host.stop() }
    host.answersList = false
    let link = TerminalHostLink(host.paths) { _ throws(Failure) in throw .notBundled }
    let connecting = Task { @MainActor in try await link.connect() }
    pumpMain(until: { host.requests == [.listTerminals] }, "前提: 一覧を待っている")
    unlink(host.paths.socket)

    try HarnessTestSupport.awaitResult { await link.stopHost() }

    XCTAssertTrue(host.requests.contains(.stopHost), "応答しない端末ホストを残している")
    _ = try HarnessTestSupport.awaitResult { await connecting.result }
  }

  func testAHostThatClosesBeforeGreetingIsNotTakenAsConnected() throws {
    let paths = paths
    let listener = try UnixSocket.listen(at: paths.socket)
    let ending = DispatchSource.makeReadSource(fileDescriptor: listener, queue: .main)
    ending.setEventHandler {
      let descriptor = try? UnixSocket.accept(from: listener)
      unlink(paths.socket)
      ending.cancel()
      descriptor.map { _ = close($0) }
    }
    ending.setCancelHandler { close(listener) }
    ending.resume()
    var next: TestTerminalHost?
    let link = TerminalHostLink(paths) { _ throws(Failure) in
      do { next = try self.startTerminalHost() } catch { throw .launchRejected(reason: "\(error)") }
      return getpid()
    }

    try HarnessTestSupport.awaitResult { try await link.connect() }

    XCTAssertNotNil(next, "終わる途中の端末ホストに、つながったとみなした")
  }

  func testEndingTheHostFreesItsPlaceEvenWhenTheHostIsStuck() throws {
    let screen = screen()
    try connect([screen])
    let peer = try HostPeer.reaching(socket)
    peer.send(.launch(.echo, as: TerminalID(1)))
    pumpMain(until: { peer.isAttached }, timeout: HostProcess.timeout, "シェルが起動する")

    try stopHost(screen)
    let end = screen.hosts[0].waitForExit()
    XCTAssertEqual(end.reason, .exit, "応じられる端末ホストは、自分で終わる")
    XCTAssertEqual(end.status, 0)

    try connect([screen])
    XCTAssertEqual(screen.hosts.count, 2)
    screen.hosts[1].signal(SIGSTOP)
    try stopHost(screen)
    XCTAssertEqual(screen.hosts[1].waitForExit().reason, .uncaughtSignal)

    try connect([screen])
    XCTAssertEqual(screen.hosts.count, 3)
    XCTAssertEqual(screen.losses, [], "頼んだ終了を、落ちたこととして伝えた")
  }

  func testTheLaunchAnswerArrivesWhileTheLauncherIsStillEnding() throws {
    let link = try link(launcher: "echo reason; while [ -e \"$0\" ]; do sleep 0.1; done")

    XCTAssertThrowsError(try HarnessTestSupport.awaitResult { try await link.connect() }) { error in
      guard case Failure.launchRejected("reason") = error else {
        return XCTFail("起動役の答えが、そのまま届かない: \(error)")
      }
    }
  }

  func testALauncherEndingWithoutAnAnswerCountsAsAHostEndingAtLaunch() throws {
    let link = try link(launcher: "echo >> \"$0.runs\"")

    XCTAssertThrowsError(try HarnessTestSupport.awaitResult { try await link.connect() }) { error in
      guard case Failure.exitedAtLaunch = error else {
        return XCTFail("答えの無い起動を、すぐ終わったものとして扱わない: \(error)")
      }
    }
    XCTAssertEqual(try Data(contentsOf: launcher.appendingPathExtension("runs")).count, 3, "起動の回数")
  }

  func testLeavingEndsTheLauncherThatHasNotAnswered() throws {
    let link = try link(
      launcher: """
        trap 'echo > "$0.ended"; exit' TERM
        echo > "$0.started"
        for _ in $(seq 600); do sleep 0.1; done
        """)
    let exists = { [launcher] name in
      FileManager.default.fileExists(atPath: launcher.appendingPathExtension(name).path)
    }
    let connecting = Task { @MainActor in try await link.connect() }
    pumpMain(until: { exists("started") }, timeout: HostProcess.timeout, "前提: 起動役が動いている")

    link.leave()

    pumpMain(until: { exists("ended") }, timeout: HostProcess.timeout, "答えていない起動役が残っている")
    _ = try HarnessTestSupport.awaitResult { await connecting.result }
  }

  private var launcher: URL {
    TestScratch.caseDir.appendingPathComponent("Contents/Helpers/orbe-terminal-host-launcher")
  }

  private func link(launcher script: String) throws -> TerminalHostLink {
    let helpers = launcher.deletingLastPathComponent()
    try FileManager.default.createDirectory(
      at: helpers.appendingPathComponent("OrbeTerminalHost.app"), withIntermediateDirectories: true)
    try Data("#!/bin/sh\n\(script)\n".utf8).write(to: launcher)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755], ofItemAtPath: launcher.path)
    return TerminalHostLink(
      paths, resources: helpers.deletingLastPathComponent().appendingPathComponent("Resources"))
  }

  private var paths: TerminalHostPaths { TerminalHostPaths(stateDirectory: TestScratch.caseDir) }
  private var socket: URL { TestScratch.caseDir.appendingPathComponent("host.sock") }

  private func processThatNeverListens() throws -> Process {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sleep")
    process.arguments = ["60"]
    try process.run()
    addTeardownBlock { process.terminate() }
    return process
  }

  private func screen(answerLimit: Duration = .seconds(10)) -> Screen {
    let screen = Screen()
    screen.link = TerminalHostLink(paths, answerLimit: answerLimit) { arguments throws(Failure) in
      if let stuckHost = screen.stuckHost {
        screen.stuckHost = nil
        return stuckHost.processIdentifier
      }
      do {
        let host = try self.startHostProcess(arguments)
        screen.hosts.append(host)
        return host.id
      } catch {
        throw .launchRejected(reason: "\(error)")
      }
    }
    screen.link.onLost = { screen.losses.append($0) }
    addTeardownBlock { @MainActor in screen.link = nil }
    return screen
  }

  private func connect(_ screens: [Screen]) throws {
    try HarnessTestSupport.awaitResult(timeout: HostProcess.timeout) {
      let attempts = screens.map { screen in
        Task { @MainActor in try await screen.link.connect() }
      }
      for attempt in attempts { try await attempt.value }
    }
  }

  private func stopHost(_ screen: Screen) throws {
    try HarnessTestSupport.awaitResult(timeout: HostProcess.timeout) {
      await screen.link.stopHost()
    }
  }

  private func runningHost() throws -> pid_t? {
    let descriptor = try UnixSocket.connect(to: socket.path)
    defer { close(descriptor) }
    return UnixSocket.peerProcess(of: descriptor)
  }
}
