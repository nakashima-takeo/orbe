import Darwin
import Foundation
import OrbeControlClient
import OrbePaths
import OrbeTestSupport
import XCTest

@testable import Orbe

extension ControlSocketProcessTests {
  private static let spawnRequest = Data(#"{"method":"spawn"}"#.utf8)
  private static let spawnReply = Data(#"{"result":{}}"#.utf8)

  private func assertUnverifiable(
    _ client: ControlClient, _ message: String, file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertThrowsError(try client.exchange(Self.spawnRequest), message, file: file, line: line) {
      XCTAssertEqual(
        ($0 as? ControlConnectionError)?.message,
        "cannot verify which Orbe instance owns the control socket", message, file: file,
        line: line)
    }
  }

  private func denyInheritedRight(_ right: String, in directory: URL) throws {
    let outcome = ControlProcess.run(
      URL(fileURLWithPath: "/bin/chmod"),
      ["+a", "everyone deny \(right),file_inherit", directory.path], env: [:])
    XCTAssertEqual(outcome.status, 0, outcome.stderr)
  }

  func testAliasWithoutAVerifiableOwnerSendsNoBytesToAnotherProcess() throws {
    let root = TestScratch.caseDir
    let original = root.appendingPathComponent(String(repeating: "A", count: 104))
    let other = root.appendingPathComponent("B")
    let alias = root.appendingPathComponent("L")
    for directory in [original, other] {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    @Sendable func pointAlias(to directory: URL) {
      unlink(alias.path)
      XCTAssertEqual(symlink(directory.path, alias.path), 0)
    }
    let path = alias.path + "/control.sock"
    pointAlias(to: original)
    let unrecorded = try bindTemporaryUnixListener(at: path)
    defer { Darwin.close(unrecorded) }
    let env = ["ORBE_STATE_DIR": alias.path]
    let physicalPath = try XCTUnwrap(OrbePaths.controlSocket(env: env)).physicalPath

    for (owner, mode) in [
      (OrbePaths.SocketOwner.unrecorded, mode_t(0o600)), (.unreadable, mode_t(0o200)),
    ] {
      XCTAssertEqual(chmod(path, mode), 0)
      XCTAssertEqual(OrbePaths.SocketIdentity(at: physicalPath)?.owner, owner)
      let client = ControlClient(socket: OrbePaths.controlSocket(env: env)) { destination in
        pointAlias(to: other)
        defer { pointAlias(to: original) }
        return ControlClient.connect(to: destination)
      }
      pointAlias(to: other)
      try withListener(at: path, expecting: ["spawn"]) {
        pointAlias(to: original)
        assertUnverifiable(client, "\(owner)")
        pointAlias(to: other)
        let fresh = ControlClient(socket: OrbePaths.controlSocket(env: env))
        XCTAssertEqual(try fresh.exchange(Self.spawnRequest), Self.spawnReply)
      }
      unlink(path)
      pointAlias(to: original)
    }
  }

  func testPhysicalPathAcceptsAnUnrecordedOwnerButNotAnUnreadableOne() throws {
    let path = ControlProcess.otherSocketPath
    let env = ["ORBE_STATE_DIR": TestScratch.caseDir.path]
    try withListener(at: path, expecting: ["spawn"]) {
      let client = ControlClient(socket: OrbePaths.controlSocket(env: env))
      XCTAssertEqual(chmod(path, 0o200), 0)
      XCTAssertEqual(OrbePaths.SocketIdentity(at: path)?.owner, .unreadable)
      assertUnverifiable(client, "属性の読取拒否")
      XCTAssertEqual(chmod(path, 0o600), 0)
      XCTAssertEqual(OrbePaths.SocketIdentity(at: path)?.owner, .unrecorded)
      XCTAssertEqual(try client.exchange(Self.spawnRequest), Self.spawnReply)
    }
  }

  func testServerWithoutAnOwnerRecordServesOnlyItsPhysicalPath() throws {
    let root = TestScratch.caseDir
    let short = root.appendingPathComponent("S")
    let long = root.appendingPathComponent(String(repeating: "x", count: 104))
    let alias = root.appendingPathComponent("L")
    for directory in [short, long] {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      try denyInheritedRight("writeextattr", in: directory)
    }
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: long)

    let instance = start(in: short)
    XCTAssertEqual(
      OrbePaths.SocketIdentity(at: instance.server.socketPath)?.owner, .unrecorded)
    let env = ControlProcess.childEnv(["ORBE_STATE_DIR": short.path])
    let result = ControlProcess.run(
      ControlProcess.executable("orbe-cli"), ["tab", "close", String(instance.target.tabId)],
      env: env)
    XCTAssertEqual(result.status, 0, result.stderr)
    XCTAssertEqual(instance.target.closedTabIds, [instance.target.tabId])

    let unverifiable = ControlServer(stateDir: alias)
    unverifiable.prepareSocket()
    defer { unverifiable.stop() }
    XCTAssertTrue(unverifiable.socketPath.isEmpty)
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: long.path), ["control.lock"])
  }

  func testUnpublishedSocketLeavesALaterSocketAndItsOwnerIntact() throws {
    let directory = TestScratch.caseDir.appendingPathComponent("state")
    try FileManager.default.createDirectory(
      at: directory.appendingPathComponent("control.lock"), withIntermediateDirectories: true)
    let destination = try XCTUnwrap(OrbePaths.listeningSocket(in: directory))
    let predecessor = try bindTemporaryUnixListener(at: destination.path)
    defer { Darwin.close(predecessor) }
    let left = OrbePaths.SocketIdentity(at: destination.path)
    let pending = try XCTUnwrap(UnpublishedControlSocket(replacing: destination))
    XCTAssertEqual(OrbePaths.SocketIdentity(at: destination.path), left)
    XCTAssertEqual(unlink(destination.path), 0)

    try withListener(at: destination.path, recordsOwner: true, expecting: ["spawn"]) {
      let later = try XCTUnwrap(OrbePaths.SocketIdentity(at: destination.path))
      guard case .process(let owner) = later.owner else { return XCTFail("\(later.owner)") }
      XCTAssertNotEqual(owner, getpid())
      XCTAssertNil(OrbePaths.claimSocket(at: destination.path))
      XCTAssertFalse(pending.publish())
      XCTAssertEqual(OrbePaths.SocketIdentity(at: destination.path), later)
      let client = ControlClient(
        socket: OrbePaths.controlSocket(env: ["ORBE_STATE_DIR": directory.path]))
      XCTAssertEqual(try client.exchange(Self.spawnRequest), Self.spawnReply)
    }
    XCTAssertEqual(
      Set(try FileManager.default.contentsOfDirectory(atPath: directory.path)),
      ["control.lock", "control.sock"])

    let instance = start(in: directory)
    XCTAssertEqual(
      OrbePaths.SocketIdentity(at: instance.server.socketPath)?.owner, .process(getpid()))
  }
}
