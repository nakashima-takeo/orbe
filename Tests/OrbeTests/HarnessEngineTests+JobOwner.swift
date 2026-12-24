import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ジョブが持つ会話は、親・子・引き継ぎ先・開き直しのすべてのプロセスが記録され、タブの側の件数に入らないこと。
extension HarnessEngineTests {
  private typealias Support = HarnessEngineTestSupport

  func testAConversationOfAJobRecordsEveryProcessAndIsNotCountedAsATab() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { Support.shutdownAll(registry) }
    let id = UUID().uuidString
    var recorded: [ProcessGroupRecord] = []
    let recorder = HarnessProcessRecorder(environment: [:]) { recorded.append($0) }
    let hub = try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(
          conversationId: id, origin: .job, owner: .job, processRecorder: recorder))
    }
    XCTAssertEqual(recorded.count, 1, "親")

    hub.submitHuman(try Support.toolLine("Agent", ["prompt": "!say done"]))
    Support.waitForOutcomes(in: hub, sessionId: "s2", atLeast: 1)
    XCTAssertEqual(recorded.count, 2, "子")
    Support.waitForOutcomes(in: hub, atLeast: 2)

    pumpMain(
      until: { hub.parentHandoffBlocker == nil }, timeout: Support.timeout,
      "前提: 子のアダプタが止まっている")
    let handoff = try Support.awaitMain { await hub.handoffRoot(to: .codex) }
    guard case .switched = handoff else { return XCTFail("\(handoff)") }
    XCTAssertEqual(recorded.count, 3, "引き継ぎ先")

    hub.submitHuman("!permission deploy")
    _ = try Support.waitForPermission(in: hub, title: "deploy")
    XCTAssertTrue(registry.isHeldByJob(conversationId: id))
    XCTAssertFalse(registry.hasActiveOrWaitingWork(conversationId: id))
    XCTAssertEqual(registry.activeOrWaitingConversationCount, 0)

    Support.awaitMainVoid { await registry.shutdown(conversationId: id) }
    XCTAssertFalse(registry.isHeldByJob(conversationId: id))
    let saved = try store.loadConversation(id: id)
    _ = try Support.awaitMain {
      try await registry.openResumed(
        saved: saved, options: Support.makeResumeOptions(owner: .job, processRecorder: recorder))
    }
    XCTAssertTrue(registry.isHeldByJob(conversationId: id))
    XCTAssertEqual(Set(recorded.map(\.number)).count, 4, "開き直し")
  }
}
