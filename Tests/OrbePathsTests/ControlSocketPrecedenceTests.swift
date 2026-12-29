import Darwin
import Foundation
import OrbePaths
import OrbeTestSupport
import XCTest

final class ControlSocketPrecedenceTests: XCTestCase {
  private var stateDir: URL {
    TestScratch.caseDir.appendingPathComponent("state", isDirectory: true)
  }

  private var socketPath: String { stateDir.appendingPathComponent("control.sock").path }

  private func physicalPath(of directory: URL) throws -> String {
    let path = try XCTUnwrap(realpath(directory.path, nil))
    defer { free(path) }
    return String(cString: path)
  }

  private func resolve(state: String? = nil, sock: String? = nil) throws -> OrbePaths.ControlSocket
  {
    var env: [String: String] = [:]
    env[OrbePaths.stateDirEnvVar] = state
    env[OrbePaths.sockEnvVar] = sock
    return try XCTUnwrap(OrbePaths.controlSocket(env: env))
  }

  func testStateDirWinsOverInheritedSock() throws {
    let parent = TestScratch.caseDir.appendingPathComponent("control.sock").path
    let socket = try resolve(state: stateDir.path, sock: parent)
    XCTAssertEqual(
      socket.physicalPath, try physicalPath(of: TestScratch.caseDir) + "/state/control.sock")
    XCTAssertFalse(socket.isEnclosingInstance)
    XCTAssertFalse(FileManager.default.fileExists(atPath: stateDir.path))
  }

  func testSockUsedWhenStateDirUnset() throws {
    for state in [nil, ""] as [String?] {
      let socket = try resolve(state: state, sock: socketPath)
      XCTAssertEqual(
        socket.physicalPath, try physicalPath(of: TestScratch.caseDir) + "/state/control.sock")
      XCTAssertTrue(socket.isEnclosingInstance)
    }
  }

  func testMissingOrEmptySockDisablesContextForBothDestinations() throws {
    let support = try FileManager.default.url(
      for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
    let bundleId = Bundle.main.bundleIdentifier ?? OrbePaths.channelBundleId
    let dir = support.appendingPathComponent(bundleId)
    for sock in [nil, ""] as [String?] {
      let standard = try resolve(sock: sock)
      XCTAssertEqual(standard, try resolve(state: dir.path))
      XCTAssertFalse(standard.isEnclosingInstance)
      let isolated = try resolve(state: stateDir.path, sock: sock)
      XCTAssertFalse(isolated.isEnclosingInstance)
    }
  }

  func testOnlyStateDirBaseCreatesTheIsolatedDirectory() throws {
    let socket = try resolve(state: stateDir.path, sock: socketPath)
    XCTAssertTrue(socket.isEnclosingInstance)
    XCTAssertFalse(FileManager.default.fileExists(atPath: stateDir.path))
    let dir = OrbePaths.stateDirBase(env: [OrbePaths.stateDirEnvVar: stateDir.path])
    XCTAssertEqual(dir?.path, stateDir.path)
    XCTAssertTrue(FileManager.default.fileExists(atPath: stateDir.path))
    XCTAssertEqual(socket.path, OrbePaths.listeningSocket(in: stateDir)?.path)
  }

  func testRelativePathsUseTheCurrentDirectory() throws {
    let cwd = FileManager.default.currentDirectoryPath
    XCTAssertTrue(try resolve(state: ".", sock: cwd + "/control.sock").isEnclosingInstance)
    XCTAssertTrue(try resolve(state: cwd + "/", sock: "./control.sock").isEnclosingInstance)
  }

  func testHomeRelativeStateDirectoryIsSharedByStorageAndClients() throws {
    for name in ["state", "\u{0301}state"] {
      let state = "~/" + name
      let absolute = NSHomeDirectory() + "/" + name
      let dir = OrbePaths.isolatedStateDir(env: [OrbePaths.stateDirEnvVar: state])
      XCTAssertEqual(dir?.path, absolute)
      let socket = try resolve(state: state, sock: absolute + "/control.sock")
      XCTAssertTrue(socket.isEnclosingInstance)
      XCTAssertEqual(socket, try resolve(sock: absolute + "/control.sock"))
    }

    let cwd = FileManager.default.currentDirectoryPath
    for name in ["~", "~user/state"] {
      let relative = OrbePaths.isolatedStateDir(env: [OrbePaths.stateDirEnvVar: name])
      XCTAssertEqual(relative?.path, cwd + "/" + name)
    }
    XCTAssertTrue(
      try resolve(state: cwd + "/~/state", sock: "~/state/control.sock").isEnclosingInstance)
  }

  func testMissingSocketUsesThePhysicalParentOfASymlinkTarget() throws {
    let nested = stateDir.appendingPathComponent("nested", isDirectory: true)
    let link = TestScratch.caseDir.appendingPathComponent("link")
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: nested)

    let target = link.path + "/.."
    let lexicalParent = TestScratch.caseDir.appendingPathComponent("control.sock").path
    let socket = try resolve(state: target, sock: socketPath)
    XCTAssertEqual(socket.path, try physicalPath(of: stateDir) + "/control.sock")
    XCTAssertTrue(socket.isEnclosingInstance)
    XCTAssertFalse(try resolve(state: target, sock: lexicalParent).isEnclosingInstance)
    XCTAssertTrue(
      try resolve(state: stateDir.path, sock: target + "/control.sock").isEnclosingInstance)
    XCTAssertFalse(FileManager.default.fileExists(atPath: socketPath))
  }

  func testMissingDescendantsOfASymlinkRetainTheirPathComponents() throws {
    let link = TestScratch.caseDir.appendingPathComponent("link")
    try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: stateDir)
    let target = link.path + "//./one/two/"
    let sock = stateDir.path + "/one/two/control.sock"
    XCTAssertTrue(try resolve(state: target, sock: sock).isEnclosingInstance)
    XCTAssertFalse(try resolve(state: target, sock: socketPath).isEnclosingInstance)
    XCTAssertFalse(FileManager.default.fileExists(atPath: stateDir.path + "/one"))
  }

  func testUnresolvedParentTraversalDoesNotMatchItsLexicalParent() throws {
    let target = stateDir.path + "/.."
    let parent = TestScratch.caseDir.appendingPathComponent("control.sock").path
    let socket = try resolve(state: target, sock: parent)
    XCTAssertEqual(socket.path, target + "/control.sock")
    XCTAssertFalse(socket.isEnclosingInstance)
    XCTAssertFalse(FileManager.default.fileExists(atPath: stateDir.path))

    let alias = TestScratch.caseDir.appendingPathComponent("alias")
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: TestScratch.caseDir)
    let unresolved = alias.path + "/state/.."
    let client = try resolve(state: unresolved, sock: target + "/control.sock")
    XCTAssertEqual(client.physicalPath, unresolved + "/control.sock")
    XCTAssertFalse(client.isEnclosingInstance)
  }

  func testParentTraversalThroughARegularFileCannotIdentifyAnInstance() throws {
    try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
    let lock = stateDir.appendingPathComponent("instance.lock")
    try Data().write(to: lock)
    let alias = TestScratch.caseDir.appendingPathComponent("L")
    try FileManager.default.createSymbolicLink(
      atPath: alias.path, withDestinationPath: lock.path + "/..")
    XCTAssertNil(OrbePaths.listeningSocket(in: lock))
    XCTAssertNil(OrbePaths.listeningSocket(in: alias))
    let invalid = alias.path + "/control.sock"
    let client = try resolve(state: alias.path, sock: socketPath)
    XCTAssertEqual(client.path, invalid)
    XCTAssertFalse(client.isEnclosingInstance)
    XCTAssertNil(client.resolvedForRequest())
    XCTAssertFalse(try resolve(state: stateDir.path, sock: invalid).isEnclosingInstance)
    XCTAssertFalse(try resolve(sock: invalid).isEnclosingInstance)
  }

  func testParentTraversalShortensTheListeningAndConnectionPaths() throws {
    let child = stateDir.appendingPathComponent(String(repeating: "x", count: 104))
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    let parent = child.path + "/.."
    let directory = try XCTUnwrap(
      OrbePaths.isolatedStateDir(env: [OrbePaths.stateDirEnvVar: parent]))
    let expected = try physicalPath(of: stateDir) + "/control.sock"
    XCTAssertLessThanOrEqual(expected.utf8CString.count, 104)
    XCTAssertEqual(OrbePaths.listeningSocket(in: directory)?.path, expected)
    XCTAssertEqual(try resolve(state: parent).path, expected)
  }

  func testListenerResolvesOnlyTheParentBeforeReplacingTheSocket() throws {
    try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
    let other = TestScratch.caseDir.appendingPathComponent("other")
    try Data().write(to: other)
    try FileManager.default.createSymbolicLink(atPath: socketPath, withDestinationPath: other.path)
    let expected = try physicalPath(of: stateDir) + "/control.sock"
    XCTAssertEqual(OrbePaths.listeningSocket(in: stateDir)?.path, expected)
  }

  func testPhysicalSocketPathAtTheByteLimitRemainsFixedAcrossLinkChanges() throws {
    let root = TestScratch.caseDir
    let prefix = try physicalPath(of: root)
    let padding = 104 - (prefix + "/界/control.sock").utf8CString.count
    XCTAssertGreaterThanOrEqual(padding, 0)
    let name = "界" + String(repeating: "x", count: max(0, padding))
    let dir = root.appendingPathComponent(name)
    let link = root.appendingPathComponent("L")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: dir)
    let expected = try physicalPath(of: dir) + "/control.sock"
    XCTAssertEqual(expected.utf8CString.count, 104)
    let listener = try XCTUnwrap(OrbePaths.listeningSocket(in: link))
    XCTAssertEqual(listener.path, expected)
    let longer = URL(fileURLWithPath: prefix + "/" + name + "x", isDirectory: true)
    try FileManager.default.createDirectory(at: longer, withIntermediateDirectories: true)
    XCTAssertEqual(try resolve(state: longer.path).path.utf8CString.count, 105)
    XCTAssertNil(OrbePaths.listeningSocket(in: longer))
    let clients = try [
      resolve(state: link.path, sock: listener.path), resolve(sock: link.path + "/control.sock"),
    ]
    try FileManager.default.removeItem(at: link)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root)
    XCTAssertTrue(listener.isCurrent)
    for client in clients {
      let destination = try XCTUnwrap(client.resolvedForRequest())
      XCTAssertEqual(destination.path, expected)
      XCTAssertTrue(destination.isEnclosingInstance)
    }
    XCTAssertFalse(try resolve(state: link.path, sock: listener.path).isEnclosingInstance)
  }

  func testShortAliasIsResolvedAtStartupAndMustKeepItsDestination() throws {
    let root = TestScratch.caseDir
    let dir = root.appendingPathComponent(String(repeating: "界", count: 35))
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    XCTAssertNil(OrbePaths.listeningSocket(in: dir))
    let link = root.appendingPathComponent("L")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: dir)
    let listener = try XCTUnwrap(OrbePaths.listeningSocket(in: link))
    XCTAssertEqual(listener.path, link.path + "/control.sock")
    let client = try resolve(state: link.path, sock: listener.path)
    XCTAssertTrue(listener.isCurrent)
    let destination = try XCTUnwrap(client.resolvedForRequest())
    XCTAssertEqual(destination.path, listener.path)
    XCTAssertTrue(destination.isEnclosingInstance)

    try FileManager.default.removeItem(at: link)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root)
    XCTAssertFalse(listener.isCurrent)
    XCTAssertFalse(client.isCurrent)
    XCTAssertNil(client.resolvedForRequest())
    let next = try resolve(state: link.path, sock: listener.path)
    XCTAssertEqual(next.path, try physicalPath(of: root) + "/control.sock")
    XCTAssertTrue(next.isCurrent)
    XCTAssertTrue(next.isEnclosingInstance)
  }

  func testSocketSymlinkMatchesOnlyTheCompletePath() throws {
    try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
    let socket = stateDir.appendingPathComponent("control.sock")
    try Data().write(to: socket)
    let alias = TestScratch.caseDir.appendingPathComponent("alias")
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: socket)
    XCTAssertTrue(try resolve(state: stateDir.path, sock: alias.path).isEnclosingInstance)
    XCTAssertFalse(try resolve(state: stateDir.path, sock: alias.path + "\0x").isEnclosingInstance)
  }
}
