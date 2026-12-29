import Darwin
import Foundation
import OrbePaths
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

  func testInvalidDirectoryCannotReplaceARunningServersSocket() throws {
    let root = TestScratch.caseDir
    let directory = root.appendingPathComponent("A")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let lock = directory.appendingPathComponent("instance.lock")
    try Data().write(to: lock)
    let instance = start(in: directory)
    let path = instance.server.socketPath
    let original = try XCTUnwrap(OrbePaths.SocketFileID(at: path))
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
      XCTAssertEqual(OrbePaths.SocketFileID(at: path), original)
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

  func testTabSendRejectsAnotherSocketAtTheSamePathDuringInput() throws {
    let directory = TestScratch.caseDir
    let first = start(in: directory)
    let path = first.server.socketPath
    let env = ControlProcess.childEnv(["ORBE_STATE_DIR": directory.path])
    let args = ["tab", "send", String(first.target.tabId)]
    var replacement: Instance?
    let result = try runSwitchingDuringInput(args, env: env) {
      replacement = start(in: directory)
    }
    let other = try XCTUnwrap(replacement)
    XCTAssertTrue(first.server.socketPath.isEmpty)
    XCTAssertEqual(path, other.server.socketPath)
    XCTAssertEqual(result.status, 1, result.stderr)
    XCTAssertTrue(other.target.resolvedTabIds.isEmpty)
    let fresh = ControlProcess.run(
      ControlProcess.executable("orbe-cli"),
      ["tab", "send", String(other.target.tabId), "--stdin"],
      env: env, stdin: "{}")
    XCTAssertEqual(fresh.status, 0, fresh.stderr)
    XCTAssertEqual(other.target.resolvedTabIds, [other.target.tabId])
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

extension ControlSocketProcessTests {
  func testMcpSendsNoBytesToAnotherProcessAtTheSamePath() throws {
    let root = TestScratch.caseDir
    let env = ControlProcess.childEnv(["ORBE_STATE_DIR": root.path])
    let bridge = try McpSession(env: env)
    defer { bridge.stop() }
    _ = try bridge.awaitResult(of: bridge.send("ping"))

    let first = start(in: root)
    _ = try bridge.call("spawn").json()
    XCTAssertEqual(first.target.spawns.count, 1)
    let path = first.server.socketPath
    first.server.stop()

    try withListener(at: path, expecting: ["spawn"]) {
      let reply = try bridge.call("spawn")
      XCTAssertTrue(reply.isError)
      XCTAssertTrue(reply.text.contains("destination changed"), reply.text)
      let fresh = try McpSession(env: env)
      defer { fresh.stop() }
      _ = try fresh.call("spawn").json()
    }
  }

  func testMcpPinsTheFirstSocketEvenWhenReplacedByTheSameProcess() throws {
    let root = TestScratch.caseDir
    let env = ControlProcess.childEnv(["ORBE_STATE_DIR": root.path])
    let bridge = try McpSession(env: env)
    defer { bridge.stop() }
    _ = try bridge.awaitResult(of: bridge.send("ping"))

    let first = start(in: root)
    _ = try bridge.call("spawn").json()
    XCTAssertEqual(first.target.spawns.count, 1)
    let path = first.server.socketPath
    let original = try XCTUnwrap(OrbePaths.SocketIdentity(at: path))

    let other = start(in: root)
    XCTAssertEqual(other.server.socketPath, path)
    let replacement = try XCTUnwrap(OrbePaths.SocketIdentity(at: path))
    XCTAssertEqual(original.ownerPID, getpid())
    XCTAssertEqual(replacement.ownerPID, original.ownerPID)
    XCTAssertNotEqual(replacement.fileID, original.fileID)
    other.server.emit(.tabClosed(tabId: other.target.tabId))

    let event = try bridge.sendCall("wait_for_event", ["after": .number(0)])
    let job = try bridge.sendCall("job_run_wait", ["runId": .string(UUID().uuidString)])
    let spawn = try bridge.sendCall("spawn")
    for id in [spawn, event, job] {
      let reply = try bridge.awaitReply(to: id)
      XCTAssertTrue(reply.isError)
      XCTAssertTrue(reply.text.contains("destination changed"), reply.text)
    }
    XCTAssertTrue(other.target.spawns.isEmpty)

    let fresh = try McpSession(env: env)
    defer { fresh.stop() }
    _ = try fresh.call("spawn").json()
    _ = try fresh.call("wait_for_event", ["after": .number(0)]).json()
    XCTAssertEqual(other.target.spawns.count, 1)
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

  func testMcpRejectsAChangedConversationSocketBeforeTheFirstCall() throws {
    let pair = try instances(longPaths: true)
    let env = ["ORBE_SOCK": pair.parent.server.socketPath]
    let bridge = try McpSession(env: env)
    defer { bridge.stop() }
    _ = try bridge.awaitResult(of: bridge.send("ping"))
    try pair.switchDestination()
    XCTAssertTrue(try bridge.call("spawn").isError)
    XCTAssertTrue(pair.other.target.spawns.isEmpty)
    let fresh = try McpSession(env: env)
    defer { fresh.stop() }
    _ = try fresh.call("spawn").json()
    XCTAssertEqual(pair.other.target.spawns.map(\.openedByJob), [false])
  }

  func testMcpRejectsAChangedShortAliasBetweenJobCalls() throws {
    let pair = try instances(longPaths: true)
    var env = pair.environment
    env["ORBE_JOB_WORKSPACE"] = UUID().uuidString
    let bridge = try McpSession(env: env)
    defer { bridge.stop() }
    _ = try bridge.call("spawn").json()
    let original = try FileManager.default.destinationOfSymbolicLink(atPath: pair.link.path)
    try pair.switchDestination()
    XCTAssertTrue(pair.parent.server.socketPath.isEmpty)
    XCTAssertTrue(try bridge.call("spawn").isError)
    XCTAssertEqual(pair.parent.target.spawns.map(\.openedByJob), [true])
    XCTAssertTrue(pair.other.target.spawns.isEmpty)
    pair.parent.server.stop()
    XCTAssertFalse(FileManager.default.fileExists(atPath: original + "/control.sock"))
    XCTAssertTrue(FileManager.default.fileExists(atPath: pair.other.server.socketPath))
  }
}
