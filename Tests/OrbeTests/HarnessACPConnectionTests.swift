import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

final class HarnessACPConnectionTests: OrbeTestCase {
  func testSessionLifecyclePromptUpdatesAndResume() throws {
    let dumpPath = TestScratch.caseDir.appendingPathComponent("session.json").path
    let updates = LockedBox<[HarnessACPSessionUpdate]>([])
    let conn = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(arguments: ["--dump-session", dumpPath]),
        events: HarnessTestSupport.makeEvents(onUpdate: { u in updates.mutate { $0.append(u) } })
      )
    }
    let createdId = conn.sessionId
    XCTAssertFalse(createdId.isEmpty)
    let stop = try HarnessTestSupport.awaitResult {
      try await conn.prompt("!thought 思考\n!say 応答\n!ran build\n!stop max_tokens")
    }
    HarnessTestSupport.closeConnection(conn)

    XCTAssertEqual(stop, .maxTokens)
    let recorded = updates.get()
    XCTAssertTrue(recorded.contains(.agentThoughtChunk("思考")))
    XCTAssertTrue(recorded.contains(.agentMessageChunk("応答")))
    XCTAssertTrue(
      recorded.contains {
        if case .toolCall(let call) = $0 { call.title == "build" } else { false }
      })
    XCTAssertTrue(
      recorded.contains {
        if case .toolCallUpdate(let u) = $0 { u.status == .completed } else { false }
      })
    let newDump = try HarnessTestSupport.readJSON(atPath: dumpPath)
    XCTAssertEqual(newDump["method"]?.stringValue, "session/new")
    XCTAssertNil(newDump["params"]?["systemPrompt"], "空 systemPrompt は追記項目を省略する")

    let resumed = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(
          arguments: ["--dump-session", dumpPath],
          opening: .resume(sessionId: createdId)
        ),
        events: HarnessTestSupport.makeEvents()
      )
    }
    defer { HarnessTestSupport.closeConnection(resumed) }
    XCTAssertEqual(resumed.sessionId, createdId, "resume 応答に sessionId が無くても要求値を保持する")
    let resumeDump = try HarnessTestSupport.readJSON(atPath: dumpPath)
    XCTAssertEqual(resumeDump["method"]?.stringValue, "session/resume")
    XCTAssertEqual(resumeDump["params"]?["sessionId"]?.stringValue, createdId)
    XCTAssertNil(resumeDump["params"]?["systemPrompt"])
  }

  func testPermissionSelectionAndPromptCancellation() throws {
    let messages = LockedBox<[String]>([])
    let seenTitle = LockedBox<String?>(nil)
    let conn = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(),
        events: HarnessTestSupport.makeEvents(
          onUpdate: { update in
            if case .agentMessageChunk(let text) = update { messages.mutate { $0.append(text) } }
          },
          onPermission: { req in
            seenTitle.set(req.toolCall.title)
            return .selected(optionId: "allow")
          }
        )
      )
    }
    defer { HarnessTestSupport.closeConnection(conn) }

    let permStop = try HarnessTestSupport.awaitResult {
      try await conn.prompt("!permission deploy")
    }
    XCTAssertEqual(permStop, .endTurn)
    XCTAssertEqual(seenTitle.get(), "deploy")
    XCTAssertEqual(messages.get().last, "permission: allow")

    let started = LockedBox(false)
    let hangStop = LockedBox<HarnessACPStopReason?>(nil)
    let conn2 = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(),
        events: HarnessTestSupport.makeEvents(onUpdate: { update in
          if case .agentMessageChunk("ready") = update { started.set(true) }
        })
      )
    }
    defer { HarnessTestSupport.closeConnection(conn2) }

    Task { hangStop.set(try? await conn2.prompt("!say ready\n!hang")) }
    pumpMain(until: { started.get() }, "cancel 前に !hang のプロンプトが開始している")
    conn2.cancel()
    pumpMain(until: { hangStop.get() != nil }, "cancel() で !hang が終了する")
    XCTAssertEqual(hangStop.get(), .cancelled)
  }

  func testCancelRightAfterPromptIsNotOvertakenWhileCooperativePoolIsBlocked() throws {
    let conn = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(deliveryQueue: .main),
        events: HarnessTestSupport.makeEvents())
    }
    defer { HarnessTestSupport.closeConnection(conn) }

    let width = ProcessInfo.processInfo.activeProcessorCount
    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    var released = false
    func releasePool() {
      guard !released else { return }
      released = true
      for _ in 0..<width { release.signal() }
    }
    defer { releasePool() }
    for _ in 0..<width {
      Task.detached { Self.blockCooperativeThread(entered: entered, release: release) }
    }
    for _ in 0..<width {
      XCTAssertEqual(entered.wait(timeout: .now() + 5), .success, "協調スレッドをすべて塞ぐ")
    }

    let stop = LockedBox<Result<HarnessACPStopReason, Error>?>(nil)
    Task { @MainActor in
      do {
        stop.set(.success(try await conn.prompt("!hang")))
      } catch {
        stop.set(.failure(error))
      }
    }
    nextTurn()
    conn.cancel()
    releasePool()

    pumpMain(until: { stop.get() != nil }, "直後の cancel() で !hang が終わる")
    XCTAssertEqual(try stop.get()?.get(), .cancelled)
  }

  private nonisolated static func blockCooperativeThread(
    entered: DispatchSemaphore, release: DispatchSemaphore
  ) {
    entered.signal()
    release.wait()
  }

  func testDeliveryOrderAndReentrancyOnDeliveryQueue() throws {
    let queue = DispatchQueue(label: "test.harness.delivery")
    let trace = LockedBox<[String]>([])
    let modelSeenInCallback = LockedBox<String?>(nil)
    let exitedSeenInExit = LockedBox<Bool?>(nil)
    let connBox = LockedBox<HarnessACPConnection?>(nil)

    let conn = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(deliveryQueue: queue),
        events: HarnessTestSupport.makeEvents(
          onUpdate: { update in
            switch update {
            case .configOptionUpdate:
              modelSeenInCallback.set(connBox.get()?.modelChoice()?.currentValue)
            case .toolCall:
              trace.mutate { $0.append("tool_call") }
            case .agentMessageChunk(let text):
              trace.mutate { $0.append("chunk:\(text)") }
            default:
              break
            }
          },
          onPermission: { _ in
            trace.mutate { $0.append("permission") }
            return .selected(optionId: "allow")
          },
          onExit: { _ in exitedSeenInExit.set(connBox.get()?.hasExited) }
        )
      )
    }
    connBox.set(conn)

    let stop = try HarnessTestSupport.awaitResult {
      try await conn.prompt("!config-update large\n!mcp-permission orbeharness Skill\n!say tail")
    }
    XCTAssertEqual(stop, .endTurn)
    let order = trace.get()
    let toolIdx = try XCTUnwrap(order.firstIndex(of: "tool_call"))
    let permIdx = try XCTUnwrap(order.firstIndex(of: "permission"))
    XCTAssertLessThan(toolIdx, permIdx, "tool_call が onPermission より先に配送される")
    XCTAssertEqual(order.last, "chunk:tail", "末尾 chunk が prompt() 完了より先に配送される")
    XCTAssertEqual(modelSeenInCallback.get(), "fake-large")

    HarnessTestSupport.closeConnection(conn)
    HarnessTestSupport.drainQueue(queue)
    XCTAssertEqual(exitedSeenInExit.get(), true)
  }

  func pythonLiteral(_ value: String) -> String {
    let escaped = value.replacingOccurrences(of: "\\", with: "\\\\")
      .replacingOccurrences(of: "\"", with: "\\\"")
    return "\"\(escaped)\""
  }
}
