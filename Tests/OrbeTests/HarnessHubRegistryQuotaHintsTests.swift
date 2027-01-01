import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class HarnessHubRegistryQuotaHintsTests: OrbeTestCase {
  typealias Support = HarnessEngineTestSupport

  func makeHintACPAdapterScript() throws -> String {
    try HarnessTestSupport.makePythonScript(
      named: "quota_hints_acp.py",
      body: """
        import json, os, sys, threading
        def make_opts(d):
          mode = {"id": "mode", "name": "Mode", "category": "mode", "type": "select",
                  "currentValue": "auto", "options": [{"value": "auto", "name": "Auto"}]}
          if d == "empty": return [mode]
          dft = {"value": "default", "name": "Default"}
          if d != "none": dft["description"] = d
          return [mode, {"id": "model", "name": "Model", "category": "model", "type": "select",
                         "currentValue": "default",
                         "options": [dft, {"value": "claude-sonnet-4-6", "name": "Sonnet 4.6"}]}]
        opts, pending, lock = make_opts(sys.argv[1]), None, threading.Lock()
        def send(o):
          with lock:
            print(json.dumps(o), flush=True)
        if len(sys.argv) > 2:
          def watch(path):
            fd = os.open(path, os.O_RDWR)
            with os.fdopen(fd, "r", encoding="utf-8") as f:
              for raw in f:
                global opts
                opts = json.loads(raw) if raw.startswith("[") else make_opts(raw.strip())
                send({"jsonrpc": "2.0", "method": "session/update",
                      "params": {"sessionId": "s-hint", "update": {
                        "sessionUpdate": "config_option_update", "configOptions": opts}}})
          threading.Thread(target=watch, args=(sys.argv[2],), daemon=True).start()
        for line in sys.stdin:
          msg = json.loads(line)
          m, mid = msg.get("method"), msg.get("id")
          if m == "initialize":
            caps = {"sessionCapabilities": {"resume": {}, "systemPrompt": {}}}
            send({"jsonrpc": "2.0", "id": mid,
                  "result": {"protocolVersion": 1, "agentCapabilities": caps}})
          elif m in ("session/new", "session/resume"):
            send({"jsonrpc": "2.0", "id": mid,
                  "result": {"sessionId": "s-hint", "configOptions": opts}})
          elif m == "session/set_config_option":
            send({"jsonrpc": "2.0", "id": mid, "result": {"configOptions": opts}})
          elif m == "session/prompt":
            text = "".join(b.get("text", "") for b in msg.get("params", {}).get("prompt", [])
                           if isinstance(b, dict) and b.get("type") == "text")
            if "hold-permission" in text:
              pending = mid
              send({"jsonrpc": "2.0", "id": 99, "method": "session/request_permission",
                    "params": {"sessionId": "s-hint",
                               "toolCall": {"toolCallId": "tc1", "title": "hold-child"},
                               "options": [{"optionId": "allow", "name": "Allow", "kind": "allow_once"}]}})
            else:
              send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}})
          elif mid == 99 and "result" in msg and pending is not None:
            send({"jsonrpc": "2.0", "id": pending, "result": {"stopReason": "end_turn"}})
            pending = None
        """
    )
  }

  func openHub(
    in registry: HarnessHubRegistry,
    script: String,
    args: [String]
  ) throws -> HarnessHub {
    try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(
          kind: .claude,
          launcher: { kind in
            guard kind == .claude else { return try await Support.fakeLauncher()(kind) }
            return HarnessAdapterCommand(executable: script, arguments: args)
          }))
    }
  }

  func makeTiedReadyHub(id: String, updatedAt: Date, desc: String) throws -> HarnessHub {
    let saved = HarnessSavedConversation(
      id: id, cwd: TestScratch.caseDir.path, workspaceId: Support.defaultWorkspaceId,
      workspaceRootPath: TestScratch.caseDir.path, title: "seed", createdAt: updatedAt,
      updatedAt: updatedAt, closure: nil, approvalPolicy: .auto,
      sessions: [
        HarnessSavedSession(
          id: "s1", seq: 1, kind: .claude, parentId: nil, agent: nil, agentSource: nil,
          model: "default", agentSessionId: "agent-\(id)", entries: [.message(text: "seed")])
      ])
    let hub = try HarnessHub.makeResumed(saved: saved, options: Support.makeResumeOptions())
    hub.rootSession.process = .ready
    hub.rootSession.latestModelChoice = claudeDefaultChoice(desc)
    return hub
  }

  func claudeDefaultChoice(_ desc: String) -> HarnessModelChoice {
    HarnessModelChoice(
      configId: "model", currentValue: "default",
      options: [HarnessACPSelectOption(value: "default", name: "Default", description: desc)])
  }

  func testLiveModelChoiceBreaksObservationTiesByConversationId() throws {
    let registry = HarnessHubRegistry(store: nil)
    defer { Support.shutdownAll(registry) }
    let tiedAt = Date(timeIntervalSince1970: 1_800_000_000)
    let idHigh = "FFFFFFFF-FFFF-4FFF-8FFF-FFFFFFFFFFFF"
    let idLow = "00000000-0000-4000-8000-000000000001"
    let tiedHigh = try makeTiedReadyHub(id: idHigh, updatedAt: tiedAt, desc: "Opus 4.6")
    let tiedLow = try makeTiedReadyHub(id: idLow, updatedAt: tiedAt, desc: "Sonnet 4.6")
    registry.entries[idHigh] = .active(tiedHigh)
    registry.entries[idLow] = .active(tiedLow)
    XCTAssertEqual(
      registry.liveModelChoice(for: .claude)?.options.first?.description, "Sonnet 4.6",
      "観測順が同じ場合は会話 ID の昇順で選択する")
    XCTAssertEqual(
      registry.liveModelChoice(for: .claude, excluding: tiedLow)?.options.first?.description,
      "Opus 4.6")
  }

  func testLiveModelChoicePrefersReadyClaudeRootOverReadyClaudeChild() throws {
    let registry = HarnessHubRegistry()
    let hub = try makeTiedReadyHub(
      id: UUID().uuidString, updatedAt: Date(), desc: "Sonnet 4.6")
    let child = HarnessSession(
      config: .init(
        id: "s2", seq: 2, kind: .claude, parent: hub.rootSession, agentIdentity: nil,
        requestedInitialModel: nil, restoredModel: "default", restoredAgentSessionId: "child",
        restoredEntries: [], initialAgentDefinition: nil),
      host: hub)
    child.process = .ready
    child.latestModelChoice = claudeDefaultChoice("Opus 4.6")
    hub.registerSession(child)
    registry.entries[hub.conversationId] = .active(hub)
    XCTAssertEqual(registry.liveModelChoice(for: .claude), claudeDefaultChoice("Sonnet 4.6"))
    XCTAssertEqual(
      registry.quotaModelHints(preferredHub: hub).claudeDefaultDescription, "Sonnet 4.6")
  }

  func testInvalidEmptyModelUpdatePreservesVerifiedChoiceAndObservationOrder() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { Support.shutdownAll(registry) }
    let script = try makeHintACPAdapterScript()
    let hub = try openHub(in: registry, script: script, args: ["Sonnet 4.6"])
    let session = hub.rootSession
    let initial = try XCTUnwrap(session.latestModelChoice)
    let sequence = try XCTUnwrap(hub.modelChoiceObservationSeqByKind[.claude])
    hub.showRootExhaustedStopBanner(
      .init(candidates: [.init(kind: .claude, model: "default", reason: .poolReserved)]))
    let verified = claudeDefaultChoice("Haiku 4.5")
    hub.recordModelChoice(
      verified, from: .init(kind: .claude, customAdapterCommand: nil), isRecoveryVerification: true)
    let newer = try openHub(in: registry, script: script, args: ["Opus 4.6"])
    let latest = try XCTUnwrap(newer.modelChoice())
    var changes = 0
    let observer = hub.addObserver { event in
      if case .sessionsChanged = event { changes += 1 }
    }
    defer { hub.removeObserver(observer) }
    session.makeACPEvents(token: session.connectionToken).onUpdate(
      .configOptionUpdate([
        .init(id: "model", name: "Model", category: "model", currentValue: "", options: [])
      ]))
    XCTAssertEqual(changes, 0)
    XCTAssertEqual(session.latestModelChoice, initial)
    XCTAssertEqual(hub.verifiedModelChoice(for: .claude), verified)
    XCTAssertEqual(hub.modelChoiceObservationSeqByKind[.claude], sequence)
    XCTAssertEqual(registry.liveModelChoice(for: .claude), latest)
    XCTAssertEqual(registry.cachedModelChoice(for: .claude), latest)
    XCTAssertEqual(store.modelChoice(for: .claude), latest)
  }

  func testSpeakingInOlderConversationPreservesLatestModelObservation() throws {
    let registry = HarnessHubRegistry()
    defer { Support.shutdownAll(registry) }
    let script = try makeHintACPAdapterScript()
    let older = try openHub(in: registry, script: script, args: ["Sonnet 4.6"])
    let newer = try openHub(in: registry, script: script, args: ["Opus 4.6"])
    pumpMain(
      until: { HarnessConversationPersistence.storedInstant(Date()) > newer.updatedAt },
      timeout: Support.timeout, "保存時刻が新しい会話の更新時刻を超えること")
    older.submitHuman("発言")
    Support.waitForOutcomes(in: older, sessionId: "s1", atLeast: 1)
    XCTAssertGreaterThan(older.updatedAt, newer.updatedAt)
    XCTAssertEqual(
      registry.liveModelChoice(for: .claude)?.options.first?.description, "Opus 4.6")
    XCTAssertEqual(registry.quotaModelHints().claudeDefaultDescription, "Opus 4.6")
    XCTAssertEqual(
      registry.quotaModelHints(preferredHub: older).claudeDefaultDescription, "Sonnet 4.6")
  }

  func testLatestClaudeChildTakesPriorityAndNotifiesWhenReleased() throws {
    try Support.stageBundledOrbeMcp()
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    let registry = runtime.hubRegistry
    defer {
      Support.shutdownAll(registry)
      runtime.finalizeForTermination()
    }
    let script = try makeHintACPAdapterScript()
    let provider = StubHarnessContextProvider()
    provider.registerAgent(.init(identity: .init(name: "w1", source: .user)))
    provider.registerAgent(.init(identity: .init(name: "w2", source: .user)))
    Support.prioritize(registry, Support.fake(.claude, "default"))
    var childLaunchCount = 0
    let childHub = try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(
          kind: .codex,
          launcher: { kind in
            if kind == .codex { return try await Support.fakeLauncher()(.codex) }
            childLaunchCount += 1
            return HarnessAdapterCommand(
              executable: script, arguments: [childLaunchCount == 1 ? "Sonnet 4.6" : "Opus 5.5"])
          },
          contextProvider: provider))
    }
    let spawn1 = try Support.toolLine("Agent", ["agent": "w1", "prompt": "hold-permission"])
    let spawn2 = try Support.toolLine("Agent", ["agent": "w2", "prompt": "hold-permission"])
    childHub.submitHuman("\(spawn1)\n\(spawn2)")
    let gate1 = try Support.waitForPermission(in: childHub, title: "hold-child", sessionId: "s2")
    let gate2 = try Support.waitForPermission(in: childHub, title: "hold-child", sessionId: "s3")
    XCTAssertEqual(childHub.modelChoice(forSession: "s2")?.options.first?.description, "Sonnet 4.6")
    XCTAssertEqual(
      registry.quotaModelHints(preferredHub: childHub).claudeDefaultDescription, "Opus 5.5",
      "親が別 CLI のハブでは .ready な子のうち seq 降順（最新子）を優先する")
    var changes: [HarnessFallbackPolicyChangeReason] = []
    runtime.onFallbackPolicyChanged = { changes.append($0) }
    try childHub.answer(inquiryId: gate2.id, with: .permission(optionId: "allow"))
    pumpMain(
      until: { childHub.sessionById["s3"]?.process == HarnessProcessState.none },
      timeout: Support.timeout, "最新の子セッションの自動休止")
    XCTAssertEqual(registry.quotaModelHints().claudeDefaultDescription, "Sonnet 4.6")
    XCTAssertTrue(changes.contains(.modelOptions(.claude)))
    try childHub.answer(inquiryId: gate1.id, with: .permission(optionId: "allow"))
    Support.waitForOutcomes(in: childHub, sessionId: "s1", atLeast: 1)
  }

  func testQuotaModelHintsPreferVerificationThenLiveThenCacheAndIgnoreDormantSessions() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { Support.shutdownAll(registry) }
    let script = try makeHintACPAdapterScript()

    let runningHub = try openHub(in: registry, script: script, args: ["Opus 4.6"])
    try openHub(in: registry, script: script, args: ["Haiku 4.5"]).prepareShutdown(
      inquiryEnding: .closed)
    let nonReadyPreferred = try HarnessHub.makeNew(Support.makeOptions(kind: .claude))
    nonReadyPreferred.rootSession.latestModelChoice = claudeDefaultChoice("Sonnet 4.6")
    func preferredHint() -> String? {
      registry.quotaModelHints(preferredHub: nonReadyPreferred).claudeDefaultDescription
    }
    XCTAssertEqual(preferredHint(), "Opus 4.6")
    nonReadyPreferred.showRootExhaustedStopBanner(
      .init(candidates: [.init(kind: .claude, model: "default", reason: .poolReserved)]))
    nonReadyPreferred.recordModelChoice(
      claudeDefaultChoice("Opus 5.5"), from: .init(kind: .claude, customAdapterCommand: nil),
      isRecoveryVerification: true)
    XCTAssertEqual(preferredHint(), "Opus 5.5")
    nonReadyPreferred.clearVerifiedModelChoice(for: .claude)
    XCTAssertEqual(preferredHint(), "Opus 4.6")
    runningHub.prepareShutdown(inquiryEnding: .closed)
    XCTAssertNil(registry.liveModelChoice(for: .claude))
    XCTAssertEqual(preferredHint(), "Haiku 4.5")
    nonReadyPreferred.recordModelChoice(
      claudeDefaultChoice("Opus 5.5"), from: .init(kind: .claude, customAdapterCommand: nil),
      isRecoveryVerification: true)
    nonReadyPreferred.prepareShutdown(inquiryEnding: .closed)
    XCTAssertEqual(preferredHint(), "Haiku 4.5")
  }
}
