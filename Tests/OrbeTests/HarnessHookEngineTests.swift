import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class HarnessHookEngineTests: OrbeTestCase {
  private typealias Support = HarnessEngineTestSupport

  var recordDir: URL { TestScratch.caseDir.appendingPathComponent("events") }

  func recordingHooks(_ events: [HarnessHookEvent]) throws -> [HarnessExtensionRuntimeHook] {
    try FileManager.default.createDirectory(at: recordDir, withIntermediateDirectories: true)
    let script = TestScratch.caseDir.appendingPathComponent("record")
    try ExtensionCatalogFixture.executable(
      at: script, "f=$(mktemp '\(recordDir.path)/event.XXXXXX'); cat > \"$f\"")
    return events.map {
      HarnessExtensionRuntimeHook(
        event: $0, source: .user, plugin: nil, pluginRootPath: TestScratch.caseDir.path,
        command: .absolutePath(script.path), args: [])
    }
  }

  func permissionHook(_ name: String, _ body: String) throws -> HarnessExtensionRuntimeHook {
    let script = TestScratch.caseDir.appendingPathComponent(name)
    try ExtensionCatalogFixture.executable(at: script, body)
    return HarnessExtensionRuntimeHook(
      event: .permissionRequest, source: .user, plugin: nil,
      pluginRootPath: TestScratch.caseDir.path, command: .absolutePath(script.path), args: [])
  }

  func recorded() -> [[String: HarnessJSONValue]] {
    let files = (try? FileManager.default.contentsOfDirectory(atPath: recordDir.path)) ?? []
    return files.compactMap { name in
      let data = FileManager.default.contents(
        atPath: recordDir.appendingPathComponent(name).path)
      return data.flatMap(HarnessJSONValue.parse(line:))?.objectValue
    }
  }

  func recorded(_ event: HarnessHookEvent) -> [[String: HarnessJSONValue]] {
    recorded().filter { $0["hook_event_name"] == .string(event.rawValue) }
  }

  func awaitRecorded(count: Int, _ message: String) {
    pumpMain(
      until: { self.recorded().filter { !$0.isEmpty }.count >= count }, timeout: Support.timeout,
      message)
    XCTAssertTrue(holds(for: 0.5) { self.recorded().count == count }, message)
  }

  func startHub(
    provider: StubHarnessContextProvider, runner: HarnessHookRunner,
    kind: HarnessAgentKind = .claude, agent: HarnessAgentDefinition? = nil,
    approvalPolicy: HarnessApprovalPolicy = .auto, adapterArguments: [String] = []
  ) throws -> HarnessHub {
    let hub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(
          kind: kind, agent: agent, approvalPolicy: approvalPolicy,
          launcher: Support.fakeLauncher(defaultArgs: adapterArguments), contextProvider: provider))
    }
    hub.hookRunner = runner
    return hub
  }

  func testNonBlockingEventsFireOncePerBoundary() throws {
    let provider = StubHarnessContextProvider()
    provider.hookSource = .fixed(try recordingHooks([.userPromptSubmit, .postToolUse, .stop]))
    let runner = HarnessHookRunner()
    let hub = try startHub(
      provider: provider, runner: runner,
      agent: .init(identity: .init(name: "worker", source: .user)))
    defer { Support.shutdown(hub) }

    let prompt =
      #"!tool-raw t1 failed run {"a":1} {"out":"x"}"# + "\n" + #"!tool-raw-delayed t2 late {"o":2}"#
    hub.submitHuman(prompt)
    Support.waitForOutcomes(in: hub, atLeast: 1)
    awaitRecorded(count: 4, "入力 1・ツール完了 2・停止 1")

    XCTAssertEqual(recorded(.userPromptSubmit).first?["prompt"], .string(prompt))
    let tools = recorded(.postToolUse).sorted {
      ($0["tool_use_id"]?.stringValue ?? "") < ($1["tool_use_id"]?.stringValue ?? "")
    }
    XCTAssertEqual(tools.map { $0["tool_use_id"] }, [.string("t1"), .string("t2")])
    XCTAssertEqual(tools.first?["status"], .string("failed"))
    XCTAssertEqual(tools.first?["tool_name"], .string("run"))
    XCTAssertEqual(tools.first?["tool_input"], .object(["a": .int(1)]))
    XCTAssertEqual(tools.first?["tool_result"], .object(["out": .string("x")]))
    XCTAssertNil(tools.first?["tool_output"], "表示用の内容が無ければ項目を省く")
    XCTAssertEqual(tools.last?["tool_result"], .null, "完了後に届いた rawOutput では発火し直さない")
    XCTAssertEqual(recorded(.stop).first?["is_root"], .bool(true))
    XCTAssertEqual(recorded(.stop).first?["agent"], .string("worker"), "親のエージェントも渡す")

    hub.submitHuman("!prompt-error -32603 {}")
    Support.waitForOutcomes(in: hub, atLeast: 2)
    awaitRecorded(count: 5, "失敗したターンは入力だけ")
    XCTAssertEqual(recorded(.stop).count, 1)
  }

  func testSentNowInputFiresUserPromptSubmitOnceWhetherOrNotCLITakesIt() throws {
    let provider = StubHarnessContextProvider()
    provider.hookSource = .fixed(try recordingHooks([.userPromptSubmit]))
    let hub = try startHub(
      provider: provider, runner: HarnessHookRunner(), adapterArguments: ["--steering"])
    defer { Support.shutdown(hub) }
    let (request, accepted, declined) = ("!await-steer", "受理される文", "!steer error")

    Support.startSteerableTurn(request, in: hub)
    try Support.queueAndSendNow(declined, in: hub)
    try Support.queueAndSendNow(accepted, in: hub)
    Support.waitForOutcomes(in: hub, atLeast: 2)
    awaitRecorded(count: 3, "届けた入力ごとに 1 回")

    XCTAssertEqual(
      Set(recorded(.userPromptSubmit).map { $0["prompt"]?.stringValue }),
      [request, accepted, declined])
  }

  func testPostToolUseSkipsSelfToolsRecordedInHistory() throws {
    let provider = StubHarnessContextProvider()
    provider.hookSource = .fixed(try recordingHooks([.postToolUse]))
    let hub = try startHub(provider: provider, runner: HarnessHookRunner(), kind: .codex)
    defer { Support.shutdown(hub) }

    hub.submitHuman(
      #"!tool-raw t1 completed ListModels {"server":"orbeharness","tool":"ListModels"} {}"#
        + "\n" + #"!tool-output t2 {"exit_code":0} body log"#)
    Support.waitForOutcomes(in: hub, atLeast: 1)
    awaitRecorded(count: 1, "自前ツール以外の 1 件だけ")

    let tool = try XCTUnwrap(recorded(.postToolUse).first)
    XCTAssertEqual(tool["tool_use_id"], .string("t2"))
    XCTAssertEqual(tool["tool_result"], .object(["exit_code": .int(0)]), "構造化結果を渡す")
    XCTAssertEqual(tool["tool_output"], .string("body\nlog"), "表示用の内容を渡す")
  }

  func testChildFiresSessionStartOnFirstConnection() throws {
    let provider = StubHarnessContextProvider()
    provider.registerAgent(.init(identity: .init(name: "worker", source: .user)))
    provider.hookSource = .fixed(try recordingHooks([.sessionStart]))
    let hub = try startHub(provider: provider, runner: HarnessHookRunner())
    defer { Support.shutdown(hub) }

    hub.submitHuman(try Support.toolLine("Agent", ["agent": "worker", "prompt": "!say ok"]))
    Support.waitForOutcomes(in: hub, atLeast: 1)
    awaitRecorded(count: 1, "子の初回接続 1 件")

    let start = try XCTUnwrap(recorded(.sessionStart).first)
    XCTAssertEqual(start["is_root"], .bool(false))
    XCTAssertEqual(start["agent"], .string("worker"))
    XCTAssertEqual(start["resumed"], .bool(false))
  }

  func testRegistryFiresSessionStartAndSessionEndOnce() throws {
    let provider = StubHarnessContextProvider()
    provider.hookSource = .fixed(try recordingHooks([.sessionStart, .sessionEnd]))
    let registry = HarnessHubRegistry()
    registry.hookRunner = HarnessHookRunner()
    defer { Support.shutdownAll(registry) }
    let id = UUID().uuidString

    let hub = try Support.awaitMain {
      try await registry.openNew(Support.makeOptions(conversationId: id, contextProvider: provider))
    }
    hub.submitHuman("!say hi")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    let closure = HarnessConversationClosure(origin: .gesture)
    _ = registry.beginShutdown(conversationId: id, closure: closure)
    _ = registry.beginShutdown(conversationId: id, closure: closure)
    awaitRecorded(count: 2, "開始 1・終了 1")

    XCTAssertEqual(recorded(.sessionStart).first?["resumed"], .bool(false))
    XCTAssertEqual(recorded(.sessionEnd).first?["reason"], .string("closed"))
    XCTAssertEqual(recorded(.sessionEnd).first?["conversation_id"], .string(id.uppercased()))
  }

  func testFatalExitFiresSessionEndOnceAndLaterCloseDoesNotRepeat() throws {
    let provider = StubHarnessContextProvider()
    provider.hookSource = .fixed(try recordingHooks([.sessionEnd]))
    let registry = HarnessHubRegistry()
    registry.hookRunner = HarnessHookRunner()
    defer { Support.shutdownAll(registry) }
    let id = UUID().uuidString

    let hub = try Support.awaitMain {
      try await registry.openNew(Support.makeOptions(conversationId: id, contextProvider: provider))
    }
    hub.submitHuman("!crash 1")
    awaitRecorded(count: 1, "致命終了 1 件")
    _ = registry.beginShutdown(
      conversationId: id, closure: HarnessConversationClosure(origin: .gesture))
    awaitRecorded(count: 1, "致命終了後のタブ閉鎖では発火しない")

    XCTAssertEqual(recorded(.sessionEnd).first?["reason"], .string("fatal_exit"))
  }

  func testPermissionHookDecidesExceptForSelfToolsAndMissingOption() throws {
    let provider = StubHarnessContextProvider()
    let runner = HarnessHookRunner()
    let hub = try startHub(provider: provider, runner: runner)
    defer { Support.shutdown(hub) }

    provider.hookSource = .fixed([try permissionHook("deny", #"echo '{"decision":"deny"}'"#)])
    hub.submitHuman("!permission gate\n!mcp-permission orbeharness Skill")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertEqual(
      Support.messages(in: hub, sessionId: "s1"), "permission: rejectpermission: allow",
      "自前ツールはフックの対象外")

    provider.hookSource = .fixed([try permissionHook("allow", #"echo '{"decision":"allow"}'"#)])
    hub.submitHuman("!permission gate2")
    Support.waitForOutcomes(in: hub, atLeast: 2)
    XCTAssertTrue(hub.entries(forSession: "s1").contains(.autoApproved(title: "gate2")))

    let options = #"[{"optionId":"always","name":"Always","kind":"allow_always"}]"#
    hub.submitHuman("!permission-custom \(options) gate3")
    let inquiry = try Support.waitForPermission(in: hub, title: "gate3", sessionId: "s1")
    try hub.answer(inquiryId: inquiry.id, with: .permission(optionId: "always"))
    Support.waitForOutcomes(in: hub, atLeast: 3)

    provider.hookSource = .fixed([try permissionHook("deny2", #"echo '{"decision":"deny"}'"#)])
    let allowOnly = #"[{"optionId":"once","name":"Once","kind":"allow_once"}]"#
    hub.submitHuman("!permission-custom \(allowOnly) gate4")
    let denied = try Support.waitForPermission(in: hub, title: "gate4", sessionId: "s1")
    try hub.answer(inquiryId: denied.id, with: .permission(optionId: "once"))
    Support.waitForOutcomes(in: hub, atLeast: 4)
  }

  func testAllowAllApprovesWithoutRunningPermissionHook() throws {
    let ran = TestScratch.caseDir.appendingPathComponent("ran").path
    let provider = StubHarnessContextProvider()
    provider.hookSource = .fixed([
      try permissionHook("deny", #": > '\#(ran)'; echo '{"decision":"deny"}'"#)
    ])
    let hub = try startHub(provider: provider, runner: HarnessHookRunner(), approvalPolicy: .never)
    defer { Support.shutdown(hub) }

    hub.submitHuman("!permission gate")
    Support.waitForOutcomes(in: hub, atLeast: 1)

    XCTAssertTrue(Support.messages(in: hub, sessionId: "s1").hasSuffix("permission: allow"))
    XCTAssertFalse(FileManager.default.fileExists(atPath: ran))
  }

  func testCancelRequestStopsRunningPermissionHook() throws {
    let ready = TestScratch.caseDir.appendingPathComponent("ready").path
    let provider = StubHarnessContextProvider()
    provider.hookSource = .fixed([try permissionHook("slow", ": > '\(ready)'; exec sleep 60")])
    let runner = HarnessHookRunner()
    let hub = try startHub(provider: provider, runner: runner)
    defer { Support.shutdown(hub) }

    hub.submitHuman("!permission-cancel \(ready) gate")
    Support.waitForOutcomes(in: hub, atLeast: 1)

    XCTAssertTrue(FileManager.default.fileExists(atPath: ready), "前提: 取消の時点でフックが実行中")
    XCTAssertTrue(Support.messages(in: hub, sessionId: "s1").hasSuffix("permission: cancelled"))
    pumpMain(until: { !runner.hasActiveRuns }, timeout: Support.timeout, "取消でフックの子が止まる")
  }

  func testSwitchingToAllowAllDiscardsRunningPermissionHookAndAutoApproves() throws {
    let ready = TestScratch.caseDir.appendingPathComponent("ready").path
    let provider = StubHarnessContextProvider()
    provider.hookSource = .fixed([
      try permissionHook("slow", #": > '\#(ready)'; sleep 60; echo '{"decision":"deny"}'"#)
    ])
    let runner = HarnessHookRunner()
    let hub = try startHub(provider: provider, runner: runner)
    defer { Support.shutdown(hub) }

    hub.submitHuman("!permission gate")
    pumpMain(
      until: { FileManager.default.fileExists(atPath: ready) }, timeout: Support.timeout,
      "前提: フックが評価中")
    XCTAssertEqual(
      try Support.awaitMain { await hub.setApprovalPolicy(.never) }, .switched(.never))
    Support.waitForOutcomes(in: hub, atLeast: 1)

    XCTAssertTrue(Support.messages(in: hub, sessionId: "s1").hasSuffix("permission: allow"))
    XCTAssertTrue(hub.entries(forSession: "s1").contains(.autoApproved(title: "gate")))
    pumpMain(until: { !runner.hasActiveRuns }, timeout: Support.timeout, "切替でフックの子が止まる")
  }
}
