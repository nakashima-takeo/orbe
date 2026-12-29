import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

final class ControlSocketProcessTests: OrbeTestCase {
  private struct Instance {
    let server: ControlServer
    let target: FakeControlTarget
  }

  private func start(in directory: URL) -> Instance {
    let server = ControlServer(stateDir: directory)
    let target = FakeControlTarget()
    server.start(target: target)
    server.queue.sync {}
    addTeardownBlock { server.stop() }
    XCTAssertTrue(FileManager.default.fileExists(atPath: server.socketPath))
    return Instance(server: server, target: target)
  }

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

  private struct Instances {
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

  private func instances(longPaths: Bool) throws -> Instances {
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
    _ args: [String], env: [String: String], instances: Instances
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
    try instances.switchDestination()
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
    let result = try runSwitchingDuringInput(["tab", "send"], env: env, instances: pair)
    XCTAssertEqual(result.status, 0, result.stderr)
    XCTAssertEqual(pair.parent.target.resolvedTabIds, [pair.parent.target.tabId])
    XCTAssertTrue(pair.other.target.resolvedTabIds.isEmpty)
  }

  func testTabSendRejectsAnInheritedTabWhenTheShortAliasChanges() throws {
    let pair = try instances(longPaths: true)
    var env = pair.environment
    env["ORBE_TAB"] = String(pair.parent.target.tabId)
    let result = try runSwitchingDuringInput(["tab", "send"], env: env, instances: pair)
    XCTAssertEqual(result.status, 1)
    XCTAssertTrue(result.stderr.contains("calling Orbe instance"), result.stderr)
    XCTAssertTrue(pair.parent.target.resolvedTabIds.isEmpty)
    XCTAssertTrue(pair.other.target.resolvedTabIds.isEmpty)
  }

  func testExplicitTabDoesNotRequireTheParentWhenTheShortAliasChanges() throws {
    let pair = try instances(longPaths: true)
    var env = pair.environment
    env["ORBE_TAB"] = String(pair.parent.target.tabId)
    let result = try runSwitchingDuringInput(
      ["tab", "send", String(pair.other.target.tabId)], env: env, instances: pair)
    XCTAssertEqual(result.status, 0, result.stderr)
    XCTAssertTrue(pair.parent.target.resolvedTabIds.isEmpty)
    XCTAssertEqual(pair.other.target.resolvedTabIds, [pair.other.target.tabId])
  }

  func testJobOriginRequiresTheParentEvenWithAnExplicitTab() throws {
    let pair = try instances(longPaths: true)
    var env = pair.environment
    env["ORBE_JOB_WORKSPACE"] = UUID().uuidString
    let result = try runSwitchingDuringInput(
      ["tab", "send", String(pair.other.target.tabId)], env: env, instances: pair)
    XCTAssertEqual(result.status, 1)
    XCTAssertTrue(result.stderr.contains("calling Orbe instance"), result.stderr)
    XCTAssertTrue(pair.other.target.resolvedTabIds.isEmpty)
  }

  func testJobRequestRejectsTheInheritedWorkspaceWhenTheShortAliasChanges() throws {
    let pair = try instances(longPaths: true)
    var env = pair.environment
    env["ORBE_JOB_WORKSPACE"] = UUID().uuidString
    let result = try runSwitchingDuringInput(["job", "emit", "pushed"], env: env, instances: pair)
    XCTAssertEqual(result.status, 1)
    XCTAssertTrue(result.stderr.contains("calling Orbe instance"), result.stderr)
  }

  func testMcpKeepsThePhysicalDestinationAcrossCalls() throws {
    let pair = try instances(longPaths: false)
    var env = pair.environment
    env["ORBE_JOB_WORKSPACE"] = UUID().uuidString
    let bridge = try McpSession(env: env)
    defer { bridge.stop() }
    _ = try bridge.call("spawn").json()
    let path = pair.parent.server.socketPath
    try pair.switchDestination()
    XCTAssertEqual(pair.parent.server.socketPath, path)
    _ = try bridge.call("spawn").json()
    XCTAssertEqual(pair.parent.target.spawns.map(\.openedByJob), [true, true])
    XCTAssertTrue(pair.other.target.spawns.isEmpty)
  }

  func testMcpRechecksJobOriginForEachCallThroughAShortAlias() throws {
    let pair = try instances(longPaths: true)
    var env = pair.environment
    env["ORBE_JOB_WORKSPACE"] = UUID().uuidString
    let bridge = try McpSession(env: env)
    defer { bridge.stop() }
    _ = try bridge.call("spawn").json()
    let original = try FileManager.default.destinationOfSymbolicLink(atPath: pair.link.path)
    try pair.switchDestination()
    XCTAssertTrue(pair.parent.server.socketPath.isEmpty)
    _ = try bridge.call("spawn").json()
    XCTAssertEqual(pair.parent.target.spawns.map(\.openedByJob), [true])
    XCTAssertEqual(pair.other.target.spawns.map(\.openedByJob), [false])
    pair.parent.server.stop()
    XCTAssertFalse(FileManager.default.fileExists(atPath: original + "/control.sock"))
    XCTAssertTrue(FileManager.default.fileExists(atPath: pair.other.server.socketPath))
  }
}
