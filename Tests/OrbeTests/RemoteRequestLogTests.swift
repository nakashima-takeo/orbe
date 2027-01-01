import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class RemoteRequestLogTests: OrbeTestCase {
  typealias Support = HarnessEngineTestSupport

  private static let refusal = ControlError(code: -32004, message: "workspace not found")

  private var starts = 0

  func key(_ device: UInt8 = 1, _ id: UUID = UUID()) -> RemoteRequestKey {
    RemoteRequestKey(deviceKey: Data([device]), requestId: id)
  }

  func reopen() -> RemoteRequestLog {
    RemoteRequestLog(directory: TestScratch.caseDir) { RemoteMac.date }
  }

  private func run(
    _ key: RemoteRequestKey, in log: RemoteRequestLog, verb: String = "start",
    refusal: ControlError? = nil, finish: @escaping @MainActor () async -> String = { "started" }
  ) async -> Result<String, ControlError> {
    await log.run(key, verb: verb, ifInterrupted: "unknown") { () throws(ControlError) in
      self.starts += 1
      if let refusal { throw refusal }
      return RemoteRequestLog.Started(ifInterrupted: "opened") { _ in await finish() }
    }
  }

  func reply(
    to key: RemoteRequestKey, in log: RemoteRequestLog, verb: String = "start",
    refusal: ControlError? = nil, finish: @escaping @MainActor () async -> String = { "started" }
  ) throws -> String {
    try Support.awaitMain {
      try await self.run(key, in: log, verb: verb, refusal: refusal, finish: finish).get()
    }
  }

  func assertRefused<Reply>(
    _ code: Int, file: StaticString = #filePath, line: UInt = #line,
    _ body: () throws -> Reply
  ) {
    XCTAssertThrowsError(try body(), file: file, line: line) {
      XCTAssertEqual(($0 as? ControlError)?.code, code, file: file, line: line)
    }
  }

  func testARequestSentAgainGetsTheFirstReplyEvenAfterReopening() throws {
    let log = reopen()
    let sent = key()
    XCTAssertEqual(try reply(to: sent, in: log), "started")
    XCTAssertEqual(try reply(to: sent, in: log, finish: { "again" }), "started")
    XCTAssertEqual(try reply(to: sent, in: reopen(), finish: { "again" }), "started")
    XCTAssertEqual(starts, 1)

    XCTAssertEqual(
      try reply(to: key(2, sent.requestId), in: log, finish: { "other" }), "other",
      "別のデバイスの同じ ID")
    assertRefused(-32602) { try reply(to: sent, in: log, verb: "send") }
    XCTAssertEqual(starts, 2)
  }

  func testARequestSentAgainDuringTheRunWaitsForTheSameReply() throws {
    let log = reopen()
    let gate = AsyncGate()
    let sent = key()
    var replies: [String?] = []
    for _ in 0..<2 {
      Task {
        let reply = await self.run(sent, in: log) {
          _ = await gate.wait()
          return "finished"
        }
        replies.append(try? reply.get())
      }
    }
    pumpMain(until: { gate.hasEntered }, "始まらない")
    nextTurn()
    XCTAssertEqual(replies, [])
    gate.release()
    pumpMain(until: { replies.count == 2 }, "同じ結果を返さない")
    XCTAssertEqual(replies, ["finished", "finished"])
    XCTAssertEqual(starts, 1)
  }

  func testARequestCutOffByAQuitIsNotRunAgain() throws {
    let file = TestScratch.caseDir.appendingPathComponent(RemoteRequestLog.fileName)
    let log = reopen()
    let gate = AsyncGate()
    let sent = key()
    var savedBeforeStart: Data?
    Task {
      await log.run(sent, verb: "start", ifInterrupted: "unknown") { () throws(ControlError) in
        savedBeforeStart = try? Data(contentsOf: file)
        return RemoteRequestLog.Started(ifInterrupted: "opened") { _ in
          _ = await gate.wait()
          return "finished"
        }
      }
    }
    pumpMain(until: { gate.hasEntered }, "始まらない")
    XCTAssertEqual(try reply(to: sent, in: reopen()), "opened", "始めた後に落ちた")
    try XCTUnwrap(savedBeforeStart).write(to: file)
    XCTAssertEqual(try reply(to: sent, in: reopen()), "unknown", "始める途中で落ちた")
    XCTAssertEqual(starts, 0)
    gate.release()
  }

  func testTheProgressSavedDuringTheRunIsReturnedAfterAQuit() throws {
    let log = reopen()
    let gate = AsyncGate()
    let sent = key()
    var finished: String?
    Task {
      let reply = await log.run(sent, verb: "start", ifInterrupted: "unknown") {
        () throws(ControlError) in
        RemoteRequestLog.Started(ifInterrupted: "preparing") { progress in
          progress.save("opened")
          _ = await gate.wait()
          return "finished"
        }
      }
      finished = try? reply.get()
    }
    pumpMain(until: { gate.hasEntered }, "始まらない")
    XCTAssertEqual(try reply(to: sent, in: reopen()), "opened")
    gate.release()
    pumpMain(until: { finished != nil }, "終わらない")
    XCTAssertEqual(finished, "finished")
    XCTAssertEqual(try reply(to: sent, in: reopen()), "finished")
  }

  func testARequestThatDidNothingCanBeSentAgain() throws {
    let log = reopen()
    let sent = key()
    assertRefused(-32004) { try reply(to: sent, in: log, refusal: Self.refusal) }
    assertRefused(-32004) { try reply(to: sent, in: reopen(), refusal: Self.refusal) }
    XCTAssertEqual(try reply(to: sent, in: log), "started")
    XCTAssertEqual(starts, 3)
  }

  func testNothingRunsWhenTheRequestCannotBeSaved() throws {
    let directory = TestScratch.caseDir.appendingPathComponent("state")
    let log = RemoteRequestLog(directory: directory)
    let sent = key()
    assertRefused(-32000) { try reply(to: sent, in: log) }
    XCTAssertEqual(starts, 0)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    XCTAssertEqual(try reply(to: sent, in: log), "started")
  }

  func testTheLatestRepliesAreKeptWhateverIsRunningOrRefused() throws {
    let log = reopen()
    let gate = AsyncGate()
    let running = key()
    var isFinished = false
    Task {
      _ = await self.run(running, in: log) {
        _ = await gate.wait()
        return "finished"
      }
      isFinished = true
    }
    pumpMain(until: { gate.hasEntered }, "始まらない")
    let later = (0..<200).map { _ in key() }
    for sent in later { _ = try reply(to: sent, in: log) }

    assertRefused(-32004) { try reply(to: key(), in: log, refusal: Self.refusal) }
    XCTAssertEqual(try reply(to: later[0], in: reopen(), finish: { "again" }), "started")
    XCTAssertEqual(try reply(to: running, in: reopen(), finish: { "again" }), "opened")

    gate.release()
    pumpMain(until: { isFinished }, "終わらない")
    XCTAssertEqual(try reply(to: later[1], in: reopen(), finish: { "again" }), "started")
    XCTAssertEqual(try reply(to: running, in: reopen(), finish: { "again" }), "finished")
    XCTAssertEqual(try reply(to: later[0], in: reopen(), finish: { "again" }), "again")
  }

  func testForgettingADeviceDropsItsRequestsAndTheReplyThatComesLater() throws {
    let log = reopen()
    let gate = AsyncGate()
    let (finished, running, other) = (key(1), key(1), key(2))
    _ = try reply(to: finished, in: log)
    _ = try reply(to: other, in: log)
    var isFinished = false
    Task {
      _ = await self.run(running, in: log) {
        _ = await gate.wait()
        return "finished"
      }
      isFinished = true
    }
    pumpMain(until: { gate.hasEntered }, "始まらない")
    log.forget(Data([1]))
    gate.release()
    pumpMain(until: { isFinished }, "終わらない")

    let reopened = reopen()
    for sent in [finished, running] {
      XCTAssertEqual(try reply(to: sent, in: reopened, finish: { "again" }), "again")
    }
    XCTAssertEqual(try reply(to: other, in: reopened, finish: { "again" }), "started")
  }

  func testAnUnreadableFileIsTakenAsEmptyAndReplacedByAPrivateOne() throws {
    let file = TestScratch.caseDir.appendingPathComponent(RemoteRequestLog.fileName).path
    XCTAssertTrue(
      FileManager.default.createFile(
        atPath: file, contents: Data("{".utf8), attributes: [.posixPermissions: 0o644]))
    let sent = key()
    XCTAssertEqual(try reply(to: sent, in: reopen()), "started")
    let mode = try FileManager.default.attributesOfItem(atPath: file)[.posixPermissions]
    XCTAssertEqual(mode as? Int, 0o600)
    XCTAssertEqual(try reply(to: sent, in: reopen(), finish: { "again" }), "started")
  }
}
