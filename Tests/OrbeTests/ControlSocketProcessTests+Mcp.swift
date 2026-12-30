import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension ControlSocketProcessTests {
  func testMcpSendsNoBytesToAProcessWithoutAnOwnerRecordAfterARecordedOne() throws {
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

  func testMcpReachesEachOrbeReopenedInTheSameStateDirectory() throws {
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
    let closed = try bridge.call("spawn")
    XCTAssertTrue(closed.isError)
    XCTAssertTrue(closed.text.contains("Orbe not running"), closed.text)

    try withListener(at: path, recordsOwner: true, expecting: ["spawn"]) {
      _ = try bridge.call("spawn").json()
    }

    let reopened = start(in: root)
    XCTAssertEqual(reopened.server.socketPath, path)
    reopened.server.emit(.tabClosed(tabId: reopened.target.tabId))
    _ = try bridge.call("wait_for_event", ["after": .number(0)]).json()
    _ = try bridge.call("spawn").json()
    XCTAssertEqual(reopened.target.spawns.count, 1)
  }

  func testMcpRejectsEveryRequestAfterTheStateDirectoryIsReplaced() throws {
    let directory = TestScratch.caseDir.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let env = ControlProcess.childEnv(["ORBE_STATE_DIR": directory.path])
    let first = start(in: directory)
    let bridge = try McpSession(env: env)
    defer { bridge.stop() }
    _ = try bridge.call("spawn").json()
    XCTAssertEqual(first.target.spawns.count, 1)

    let other = try replaceStateDirectory(directory)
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
