import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessEngineTests {
  private typealias Support = HarnessEngineTestSupport

  @MainActor private struct Connection {
    let session = TestScratch.caseDir.appendingPathComponent("session.json")
    let environment = TestScratch.caseDir.appendingPathComponent("env.json")

    var launcher: HarnessAdapterLauncher {
      Support.fakeLauncher(
        defaultArgs: ["--dump-session", session.path, "--dump-env", environment.path])
    }

    func takeJobWorkspaces() throws -> [HarnessJSONValue?] {
      let name = "ORBE_JOB_WORKSPACE"
      let servers = try HarnessTestSupport.readJSON(atPath: session.path)["params"]?["mcpServers"]
      let control = servers?.arrayValue?.first { $0["name"] == .string("orbecontrol") }
      let given = control?["env"]?.arrayValue?.first { $0["name"] == .string(name) }
      let environment = try HarnessTestSupport.readJSON(atPath: environment.path)
      for file in [session, self.environment] { try FileManager.default.removeItem(at: file) }
      return [environment[name], given?["value"]]
    }
  }

  func testEveryConnectionOfAJobIsRecordedAndGivenItsWorkspaceButNotCountedAsATab() throws {
    prepareControlSocket()
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { Support.shutdownAll(registry) }
    let id = UUID().uuidString
    var recorded: [pid_t] = []
    let record: @Sendable (pid_t) -> ProcessGroupRecord = { [folder = TestScratch.caseDir] in
      ProcessGroupRecord(file: folder.appendingPathComponent("group-\($0)"))
    }
    let recorder = HarnessProcessRecorder(environment: [:], record: record) {
      recorded.append($0)
      XCTAssertNotNil(record($0).time, "番号を保存する前に、記録が無い")
    }
    let connection = Connection()
    let workspace = HarnessJSONValue.string(Support.defaultWorkspaceId.uuidString)
    let hub = try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(
          conversationId: id, origin: .job, launcher: connection.launcher, owner: .job,
          processRecorder: recorder))
    }
    XCTAssertEqual(recorded.count, 1, "親")
    XCTAssertEqual(try connection.takeJobWorkspaces(), [workspace, workspace], "親")

    hub.submitHuman(try Support.toolLine("Agent", ["prompt": "!say done"]))
    Support.waitForOutcomes(in: hub, sessionId: "s2", atLeast: 1)
    XCTAssertEqual(recorded.count, 2, "子")
    XCTAssertEqual(try connection.takeJobWorkspaces(), [workspace, workspace], "子")
    Support.waitForOutcomes(in: hub, atLeast: 2)

    pumpMain(
      until: { hub.parentHandoffBlocker == nil && !hub.isRootTurnActive }, timeout: Support.timeout,
      "前提: 子のアダプタが止まっている")
    let handoff = try Support.awaitMain { await hub.handoffRoot(to: .codex) }
    guard case .switched = handoff else { return XCTFail("\(handoff)") }
    XCTAssertEqual(recorded.count, 3, "引き継ぎ先")
    XCTAssertEqual(try connection.takeJobWorkspaces(), [workspace, workspace], "引き継ぎ先")

    hub.submitHuman("!permission deploy")
    _ = try Support.waitForPermission(in: hub, title: "deploy")
    XCTAssertTrue(registry.isHeldByJob(conversationId: id))
    XCTAssertFalse(registry.hasActiveOrWaitingWork(conversationId: id))
    XCTAssertEqual(registry.activeOrWaitingConversationCount, 0)

    Support.awaitMainVoid { await registry.shutdown(conversationId: id) }
    XCTAssertFalse(registry.isHeldByJob(conversationId: id))
    XCTAssertEqual(recorded.filter { record($0).exists }, [], "止まったプロセスの記録が残っている")
    let saved = try store.loadConversation(id: id)
    _ = try Support.awaitMain {
      try await registry.openResumed(
        saved: saved,
        options: Support.makeResumeOptions(
          launcher: connection.launcher, owner: .job, processRecorder: recorder))
    }
    XCTAssertTrue(registry.isHeldByJob(conversationId: id))
    XCTAssertEqual(Set(recorded).count, 4, "開き直し")
    XCTAssertEqual(try connection.takeJobWorkspaces(), [workspace, workspace], "開き直し")

    _ = try Support.awaitMain {
      try await registry.openNew(Support.makeOptions(launcher: connection.launcher))
    }
    XCTAssertEqual(try connection.takeJobWorkspaces(), [nil, nil], "利用者の会話")
  }
}
