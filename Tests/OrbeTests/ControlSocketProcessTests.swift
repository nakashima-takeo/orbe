import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

final class ControlSocketProcessTests: OrbeTestCase {
  struct Instance {
    let server: ControlServer
    let target: FakeControlTarget
  }

  func start(
    in directory: URL, target: FakeControlTarget = FakeControlTarget()
  ) -> Instance {
    let server = ControlServer(stateDir: directory)
    server.start(target: target)
    server.queue.sync {}
    addTeardownBlock { server.stop() }
    XCTAssertTrue(FileManager.default.fileExists(atPath: server.socketPath))
    return Instance(server: server, target: target)
  }

  struct Instances {
    let parent: Instance
    let other: Instance
    let link: URL
    let otherDirectory: URL

    var environment: [String: String] {
      ControlProcess.childEnv(["ORBE_STATE_DIR": link.path, "ORBE_SOCK": parent.server.socketPath])
    }

    func switchDestination() throws {
      try FileManager.default.removeItem(at: link)
      try FileManager.default.createSymbolicLink(at: link, withDestinationURL: otherDirectory)
    }
  }

  func instances(longPaths: Bool) throws -> Instances {
    let root = TestScratch.caseDir
    let prefix = longPaths ? String(repeating: "x", count: 104) : ""
    let parent = root.appendingPathComponent(prefix + "A")
    let other = root.appendingPathComponent(prefix + "B")
    let link = root.appendingPathComponent("L")
    let otherLink = root.appendingPathComponent("R")
    for directory in [parent, other] {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: parent)
    try FileManager.default.createSymbolicLink(at: otherLink, withDestinationURL: other)
    let first = start(in: link)
    let second = start(in: otherLink)
    XCTAssertEqual(first.server.socketPath == link.path + "/control.sock", longPaths)
    return Instances(parent: first, other: second, link: link, otherDirectory: other)
  }

  private func runSwitchingDuringInput(
    _ args: [String], env: [String: String], change: () throws -> Void
  ) throws -> (status: Int32, stderr: String) {
    let process = Process()
    process.executableURL = ControlProcess.executable("orbe-cli")
    process.arguments = args + ["--stdin"]
    process.environment = env
    let input = Pipe()
    let errors = Pipe()
    process.standardInput = input.fileHandleForReading
    process.standardOutput = FileHandle.nullDevice
    process.standardError = errors
    try input.fileHandleForWriting.write(contentsOf: Data("{}".utf8))
    try process.run()
    defer { if process.isRunning { process.terminate() } }

    var reader = pollfd(
      fd: input.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
    guard
      waitUntil(ControlProcess.processTimeout, { poll(&reader, 1, 0) == 0 && process.isRunning })
    else {
      XCTFail("標準入力の読み取りを確認できませんでした")
      return (-1, "")
    }
    try change()
    try input.fileHandleForWriting.close()
    guard waitUntil(ControlProcess.processTimeout, { !process.isRunning }) else {
      XCTFail("標準入力の終了後に orb が終了しませんでした")
      return (-1, "")
    }
    let data = errors.fileHandleForReading.readDataToEndOfFile()
    return (process.terminationStatus, try XCTUnwrap(String(data: data, encoding: .utf8)))
  }

  func testTabSendUsesTheOriginalInstanceWhileWaitingForInput() throws {
    let pair = try instances(longPaths: false)
    var env = pair.environment
    env["ORBE_TAB"] = String(pair.parent.target.tabId)
    let result = try runSwitchingDuringInput(
      ["tab", "send"], env: env, change: pair.switchDestination)
    XCTAssertEqual(result.status, 0, result.stderr)
    XCTAssertEqual(pair.parent.target.resolvedTabIds, [pair.parent.target.tabId])
    XCTAssertTrue(pair.other.target.resolvedTabIds.isEmpty)
  }

  func testTabSendRejectsAReplacedPhysicalSocketDuringInput() throws {
    let pair = try instances(longPaths: false)
    var env = pair.environment
    env["ORBE_TAB"] = String(pair.parent.target.tabId)
    let path = pair.parent.server.socketPath
    let other = pair.other.server.socketPath
    let result = try runSwitchingDuringInput(["tab", "send"], env: env) {
      try FileManager.default.removeItem(atPath: path)
      try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: other)
    }
    XCTAssertEqual(result.status, 1, result.stderr)
    XCTAssertTrue(pair.parent.target.resolvedTabIds.isEmpty)
    XCTAssertTrue(pair.other.target.resolvedTabIds.isEmpty)
    let fresh = ControlProcess.run(
      ControlProcess.executable("orbe-cli"),
      ["tab", "send", String(pair.other.target.tabId), "--stdin"],
      env: env, stdin: "{}")
    XCTAssertEqual(fresh.status, 0, fresh.stderr)
    XCTAssertEqual(pair.other.target.resolvedTabIds, [pair.other.target.tabId])
  }

  func testTabSendReachesTheOrbeReopenedInTheSameStateDirectoryDuringInput() throws {
    let directory = TestScratch.caseDir
    let first = start(in: directory)
    let path = first.server.socketPath
    let env = ControlProcess.childEnv([
      "ORBE_STATE_DIR": directory.path, "ORBE_SOCK": path,
      "ORBE_TAB": String(first.target.tabId),
    ])
    var reopened: Instance?
    let result = try runSwitchingDuringInput(["tab", "send"], env: env) {
      first.server.stop()
      reopened = start(in: directory, target: first.target)
    }
    XCTAssertEqual(reopened?.server.socketPath, path)
    XCTAssertEqual(result.status, 0, result.stderr)
    XCTAssertEqual(first.target.resolvedTabIds, [first.target.tabId])
  }

  func testTabSendRejectsAReplacedStateDirectoryDuringInput() throws {
    let directory = TestScratch.caseDir.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let first = start(in: directory)
    let path = first.server.socketPath
    let env = ControlProcess.childEnv(["ORBE_STATE_DIR": directory.path])
    let args = ["tab", "send", String(first.target.tabId)]
    var replacement: Instance?
    let result = try runSwitchingDuringInput(args, env: env) {
      replacement = try replaceStateDirectory(directory)
    }
    let other = try XCTUnwrap(replacement)
    XCTAssertTrue(first.server.socketPath.isEmpty)
    XCTAssertEqual(path, other.server.socketPath)
    XCTAssertEqual(result.status, 1, result.stderr)
    XCTAssertTrue(first.target.resolvedTabIds.isEmpty)
    XCTAssertTrue(other.target.resolvedTabIds.isEmpty)
    let fresh = ControlProcess.run(
      ControlProcess.executable("orbe-cli"),
      ["tab", "send", String(other.target.tabId), "--stdin"],
      env: env, stdin: "{}")
    XCTAssertEqual(fresh.status, 0, fresh.stderr)
    XCTAssertEqual(other.target.resolvedTabIds, [other.target.tabId])
  }

  func replaceStateDirectory(_ directory: URL) throws -> Instance {
    let moved = directory.deletingLastPathComponent().appendingPathComponent("moved")
    try FileManager.default.moveItem(at: directory, to: moved)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return start(in: directory)
  }

  func testTabSendRejectsAnInheritedTabWhenTheShortAliasChanges() throws {
    let pair = try instances(longPaths: true)
    var env = pair.environment
    env["ORBE_TAB"] = String(pair.parent.target.tabId)
    let result = try runSwitchingDuringInput(
      ["tab", "send"], env: env, change: pair.switchDestination)
    XCTAssertEqual(result.status, 1)
    XCTAssertTrue(result.stderr.contains("calling Orbe instance"), result.stderr)
    XCTAssertTrue(pair.parent.target.resolvedTabIds.isEmpty)
    XCTAssertTrue(pair.other.target.resolvedTabIds.isEmpty)
  }

  func testExplicitTabRequiresAStableDestinationDuringInput() throws {
    let pair = try instances(longPaths: true)
    var env = pair.environment
    env["ORBE_TAB"] = String(pair.parent.target.tabId)
    let args = ["tab", "send", String(pair.other.target.tabId)]
    let result = try runSwitchingDuringInput(args, env: env, change: pair.switchDestination)
    XCTAssertEqual(result.status, 1, result.stderr)
    XCTAssertTrue(pair.parent.target.resolvedTabIds.isEmpty)
    XCTAssertTrue(pair.other.target.resolvedTabIds.isEmpty)
    let fresh = ControlProcess.run(
      ControlProcess.executable("orbe-cli"), args + ["--stdin"], env: env, stdin: "{}")
    XCTAssertEqual(fresh.status, 0, fresh.stderr)
    XCTAssertEqual(pair.other.target.resolvedTabIds, [pair.other.target.tabId])
  }

  func testAgentSpawnCannotSendTheCurrentWorkspaceToAnotherInstance() throws {
    let pair = try instances(longPaths: true)
    let workspace = UUID()
    pair.parent.target.workspaces = [["id": workspace.uuidString, "active": true]]
    let args = ["agent", "spawn", "--workspace", "current"]
    let env = pair.environment
    let stable = ControlProcess.run(
      ControlProcess.executable("orbe-cli"), args + ["--stdin"], env: env, stdin: "{}")
    XCTAssertEqual(stable.status, 0, stable.stderr)
    XCTAssertEqual(pair.parent.target.agentSpawns.map(\.workspaceId), [workspace])
    XCTAssertEqual(pair.parent.target.workspaceListCount, 1)
    let result = try runSwitchingDuringInput(args, env: env) {
      XCTAssertEqual(pair.parent.target.workspaceListCount, 2)
      try pair.switchDestination()
    }
    XCTAssertEqual(result.status, 1, result.stderr)
    XCTAssertEqual(pair.parent.target.agentSpawns.count, 1)
    XCTAssertTrue(pair.other.target.agentSpawns.isEmpty)
  }

  func testJobOriginRequiresTheParentEvenWithAnExplicitTab() throws {
    let pair = try instances(longPaths: true)
    var env = pair.environment
    env["ORBE_JOB_WORKSPACE"] = UUID().uuidString
    let result = try runSwitchingDuringInput(
      ["tab", "send", String(pair.other.target.tabId)], env: env, change: pair.switchDestination)
    XCTAssertEqual(result.status, 1)
    XCTAssertTrue(result.stderr.contains("calling Orbe instance"), result.stderr)
    XCTAssertTrue(pair.other.target.resolvedTabIds.isEmpty)
  }

  func testJobRequestRejectsTheInheritedWorkspaceWhenTheShortAliasChanges() throws {
    let pair = try instances(longPaths: true)
    var env = pair.environment
    env["ORBE_JOB_WORKSPACE"] = UUID().uuidString
    let result = try runSwitchingDuringInput(
      ["job", "emit", "pushed"], env: env, change: pair.switchDestination)
    XCTAssertEqual(result.status, 1)
    XCTAssertTrue(result.stderr.contains("calling Orbe instance"), result.stderr)
  }
}
