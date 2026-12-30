import Darwin
import Foundation
import OrbePaths
import OrbeTestSupport
import XCTest

@testable import Orbe

extension ControlSocketProcessTests {
  func testParentStateDirectoryConnectsFromALongWorkingDirectory() throws {
    let child = TestScratch.caseDir.appendingPathComponent(String(repeating: "x", count: 104))
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    let instance = start(in: URL(fileURLWithPath: child.path + "/..", isDirectory: true))
    XCTAssertLessThanOrEqual(instance.server.socketPath.utf8CString.count, 104)
    let env = ControlProcess.childEnv([
      "ORBE_STATE_DIR": "..", "ORBE_SOCK": instance.server.socketPath,
      "ORBE_TAB": String(instance.target.tabId),
    ])
    let result = ControlProcess.run(
      ControlProcess.executable("orbe-cli"), ["tab", "close"], env: env, cwd: child.path)
    XCTAssertEqual(result.status, 0, result.stderr)
    XCTAssertEqual(instance.target.closedTabIds, [instance.target.tabId])
  }

  func testRelativeAliasConnectsFromALongWorkingDirectoryToALongStateDirectory() throws {
    let root = TestScratch.caseDir
    let child = root.appendingPathComponent(String(repeating: "D", count: 104))
    let state = root.appendingPathComponent(String(repeating: "Q", count: 104))
    for directory in [child, state] {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    let alias = root.appendingPathComponent("L")
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: state)
    let instance = start(in: URL(fileURLWithPath: child.path + "/../L", isDirectory: true))
    let parent = try XCTUnwrap(realpath(root.path, nil))
    defer { free(parent) }
    XCTAssertEqual(instance.server.socketPath, String(cString: parent) + "/L/control.sock")
    let env = ControlProcess.childEnv([
      "ORBE_STATE_DIR": "../L", "ORBE_SOCK": instance.server.socketPath,
      "ORBE_TAB": String(instance.target.tabId),
    ])
    let result = ControlProcess.run(
      ControlProcess.executable("orbe-cli"), ["tab", "close"], env: env, cwd: child.path)
    XCTAssertEqual(result.status, 0, result.stderr)
    XCTAssertEqual(instance.target.closedTabIds, [instance.target.tabId])
  }

  func testStateDirectoryBehindARelativeAliasConnectsFromALongWorkingDirectory() throws {
    let root = TestScratch.caseDir
    let child = root.appendingPathComponent(String(repeating: "D", count: 104))
    let target = root.appendingPathComponent(String(repeating: "Q", count: 104))
    let state = target.appendingPathComponent("state")
    for directory in [child, state] {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    try FileManager.default.createSymbolicLink(
      at: root.appendingPathComponent("L"), withDestinationURL: target)
    let instance = start(in: URL(fileURLWithPath: child.path + "/../L/state", isDirectory: true))
    for path in ["../L/state", state.path] {
      let env = ControlProcess.childEnv([
        "ORBE_STATE_DIR": path, "ORBE_SOCK": instance.server.socketPath,
        "ORBE_TAB": String(instance.target.tabId),
      ])
      let result = ControlProcess.run(
        ControlProcess.executable("orbe-cli"), ["tab", "close"], env: env, cwd: child.path)
      XCTAssertEqual(result.status, 0, "\(path): \(result.stderr)")
    }
    let tab = instance.target.tabId
    XCTAssertEqual(instance.target.closedTabIds, [tab, tab])
  }

  func testInvalidDirectoryCannotReplaceARunningServersSocket() throws {
    let root = TestScratch.caseDir
    let directory = root.appendingPathComponent("A")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let lock = directory.appendingPathComponent("instance.lock")
    try Data().write(to: lock)
    let instance = start(in: directory)
    let path = instance.server.socketPath
    let original = try XCTUnwrap(OrbePaths.FileID(socketAt: path))
    let alias = root.appendingPathComponent("L")
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: directory)
    let pending = ControlServer(stateDir: alias)
    try FileManager.default.removeItem(at: alias)
    try FileManager.default.createSymbolicLink(
      atPath: alias.path, withDestinationPath: lock.path + "/..")
    let invalid = ControlServer(stateDir: alias)
    let other = FakeControlTarget()
    for server in [pending, invalid] {
      server.start(target: other)
      addTeardownBlock { server.stop() }
      server.queue.sync {}
      XCTAssertEqual(OrbePaths.FileID(socketAt: path), original)
    }
    XCTAssertTrue(pending.socketPath.isEmpty)
    XCTAssertTrue(invalid.socketPath.isEmpty)
    let env = ControlProcess.childEnv(["ORBE_STATE_DIR": directory.path])
    let result = ControlProcess.run(
      ControlProcess.executable("orbe-cli"), ["tab", "close", String(instance.target.tabId)],
      env: env)
    XCTAssertEqual(result.status, 0, result.stderr)
    XCTAssertEqual(instance.target.closedTabIds, [instance.target.tabId])
    XCTAssertTrue(other.closedTabIds.isEmpty)
  }
}
