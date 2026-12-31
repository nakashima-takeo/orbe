import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

final class HostProcessTests: OrbeTestCase {
  private static let shell = TerminalID(1)

  func testARunningShellStaysReachableWhileAHostStartedLaterAndAnUnusedOneEnd() throws {
    let folder = try stateFolder("used")
    let host = try startHostProcess(["--state-dir", folder.path])
    let first = try peer(in: folder)
    first.send(.launch(.echo, as: Self.shell))
    pumpMain(until: { first.isAttached }, timeout: HostProcess.timeout, "シェルが起動する")
    XCTAssertFalse(try canLock(folder), "動いている端末ホストの専有が、版の違う端末ホストから見えない")
    first.close()
    pumpMain(until: { first.isClosed }, "画面側の接続が切れる")

    let unused = try startHostProcess(["--state-dir", stateFolder("unused").path])
    let later = try startHostProcess(["--state-dir", folder.path])
    let (unusedEnd, laterEnd) = (unused.waitForExit(), later.waitForExit())

    XCTAssertEqual(unusedEnd.reason, .exit)
    XCTAssertEqual(unusedEnd.status, 0, "使われていない端末ホスト")
    XCTAssertEqual(laterEnd.reason, .exit)
    XCTAssertEqual(laterEnd.status, 1, "後から起動した端末ホスト")
    XCTAssertTrue(host.isRunning, "シェルのある端末ホスト")
    let second = try peer(in: folder)
    second.send(.open(Self.shell))
    second.send(.requestScreen(size: HostedShell.size, encoding: .vt))
    second.type("typed\n")
    second.waitForText("got typed")
  }

  func testTheTerminationSignalEndsTheHostOnlyWhileNoScreenIsConnected() throws {
    let folder = try stateFolder("state")
    let host = try startHostProcess(["--state-dir", folder.path])
    let peer = try peer(in: folder)
    peer.send(.launch(.echo, as: Self.shell))
    peer.send(.requestScreen(size: HostedShell.size, encoding: .vt))
    pumpMain(until: { peer.isAttached }, timeout: HostProcess.timeout, "シェルが起動する")

    host.signal(SIGTERM)
    peer.type("typed\n")
    peer.waitForText("got typed")

    peer.close()
    pumpMain(
      until: {
        host.signal(SIGTERM)
        return !host.isRunning
      }, timeout: HostProcess.timeout, "画面側がつながっていない端末ホストが終わる")
    let end = host.waitForExit()
    XCTAssertEqual(end.reason, .exit)
    XCTAssertEqual(end.status, 0)
    for name in ["host.sock", "report.sock"] {
      let socket = folder.appendingPathComponent(name)
      XCTAssertFalse(FileManager.default.fileExists(atPath: socket.path), name)
    }
  }

  func testALaunchThatFailsIsAnsweredWithItsReason() {
    let missing = TestScratch.caseDir.appendingPathComponent("missing.app")

    let launch = ControlProcess.run(
      ControlProcess.executable("orbe-terminal-host-launcher"),
      [missing.path, "--state-dir", TestScratch.caseDir.path], env: ControlProcess.childEnv())

    let answer = launch.stdout.trimmingCharacters(in: .newlines)
    XCTAssertFalse(answer.isEmpty, "起動できない理由が無い")
    XCTAssertNil(pid_t(answer), "起動していないのに、プロセス番号を答えた")
  }

  func testTheHostOpensMoreFilesThanItsLimitAtLaunchAndLeavesShellsThatLimit() throws {
    let folder = try stateFolder("state")
    _ = try startHostProcess(["--state-dir", folder.path])

    let peers = try (0..<HostProcess.openFileLimit).map { _ in try peer(in: folder) }
    pumpMain(
      until: { peers.allSatisfy { !$0.messages.isEmpty } }, timeout: HostProcess.timeout,
      "名乗りの届かない接続: \(peers.filter(\.messages.isEmpty).count)")

    peers[0].send(.launch(.sh("echo \"limit $(ulimit -n)\""), as: Self.shell))
    peers[0].send(.requestScreen(size: HostedShell.size, encoding: .vt))
    peers[0].waitForText("limit \(HostProcess.openFileLimit)\r\n")
  }

  private func stateFolder(_ name: String) throws -> URL {
    let folder = TestScratch.caseDir.appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }

  private func peer(in folder: URL) throws -> HostPeer {
    try .reaching(folder.appendingPathComponent("host.sock"))
  }

  private func canLock(_ folder: URL) throws -> Bool {
    let file = try FileHandle(
      forUpdating: folder.appendingPathComponent("terminal-host.lock"))
    return flock(file.fileDescriptor, LOCK_EX | LOCK_NB) == 0
  }
}
