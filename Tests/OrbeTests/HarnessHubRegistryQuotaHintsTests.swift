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
                opts = make_opts(raw.strip())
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
    args: [String],
    kind: HarnessAgentKind = .claude
  ) throws -> HarnessHub {
    try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(
          kind: kind,
          launcher: { _ in HarnessAdapterCommand(executable: script, arguments: args) }))
    }
  }

  func makeTiedReadyHub(id: String, updatedAt: Date, desc: String) throws -> HarnessHub {
    let saved = HarnessSavedConversation(
      id: id, cwd: TestScratch.caseDir.path, workspaceId: Support.defaultWorkspaceId,
      workspaceRootPath: TestScratch.caseDir.path, title: "seed", createdAt: updatedAt,
      updatedAt: updatedAt, closure: nil, approvalPolicy: .auto,
      sessions: [
        HarnessSavedSession(
          id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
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

  func testLiveModelChoiceOrdersByUpdatedAtThenConversationIdAndReadyRootBeforeChild() throws {
    try Support.stageBundledOrbeMcp()
    let registry = HarnessHubRegistry(store: nil)
    defer { Support.shutdownAll(registry) }
    let tiedAt = Date(timeIntervalSince1970: 1_800_000_000)
    let idHigh = "FFFFFFFF-FFFF-4FFF-8FFF-FFFFFFFFFFFF"
    let idLow = "00000000-0000-4000-8000-000000000001"
    let tiedHigh = try makeTiedReadyHub(id: idHigh, updatedAt: tiedAt, desc: "Opus 4.6")
    let tiedLow = try makeTiedReadyHub(id: idLow, updatedAt: tiedAt, desc: "Sonnet 4.6")
    registry.entries[idHigh] = .active(tiedHigh)
    registry.entries[idLow] = .active(tiedLow)
    XCTAssertEqual(tiedHigh.updatedAt, tiedLow.updatedAt)
    XCTAssertEqual(
      registry.liveModelChoice(for: .claude)?.options.first?.description, "Sonnet 4.6",
      "updatedAt 同値なら conversationId 昇順で決定論的に選ぶ")
    XCTAssertEqual(
      registry.liveModelChoice(for: .claude, excluding: tiedLow)?.options.first?.description,
      "Opus 4.6")
    registry.entries.removeAll()

    let script = try makeHintACPAdapterScript()
    let hubOlder = try openHub(in: registry, script: script, args: ["Sonnet 4.6"])
    let hubNewer = try openHub(in: registry, script: script, args: ["Opus 4.6"])
    hubNewer.submitHuman("bump-newer")
    Support.waitForOutcomes(in: hubNewer, sessionId: "s1", atLeast: 1)
    XCTAssertGreaterThan(hubNewer.updatedAt, hubOlder.updatedAt)
    XCTAssertEqual(
      registry.liveModelChoice(for: .claude)?.options.first?.description, "Opus 4.6",
      "updatedAt 降順を優先する")

    let provider = StubHarnessContextProvider()
    provider.registerRole(.init(identity: .init(name: "w1", source: .user)))
    provider.registerRole(.init(identity: .init(name: "w2", source: .user)))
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
    let spawn1 = try Support.toolLine("Agent", ["role": "w1", "prompt": "hold-permission"])
    let spawn2 = try Support.toolLine("Agent", ["role": "w2", "prompt": "hold-permission"])
    childHub.submitHuman("\(spawn1)\n\(spawn2)")
    let gate1 = try Support.waitForPermission(in: childHub, title: "hold-child", sessionId: "s2")
    let gate2 = try Support.waitForPermission(in: childHub, title: "hold-child", sessionId: "s3")
    XCTAssertEqual(childHub.modelChoice(forSession: "s2")?.options.first?.description, "Sonnet 4.6")
    XCTAssertEqual(
      registry.quotaModelHints(preferredHub: childHub).claudeDefaultDescription, "Opus 5.5",
      "親が別 CLI のハブでは .ready な子のうち seq 降順（最新子）を優先する")
    try childHub.answer(inquiryId: gate1.id, with: .permission(optionId: "allow"))
    try childHub.answer(inquiryId: gate2.id, with: .permission(optionId: "allow"))
    Support.waitForOutcomes(in: childHub, sessionId: "s1", atLeast: 1)
  }

  func testQuotaModelHintsPrioritizesPreferredHubIncludingNonReadyThenOtherLiveThenCache() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { Support.shutdownAll(registry) }
    let script = try makeHintACPAdapterScript()

    XCTAssertEqual(
      registry.commitModelCache(
        kind: .claude, choice: claudeDefaultChoice("Haiku 4.5"), origin: .acp),
      .saved)
    XCTAssertNil(registry.liveModelChoice(for: .claude))
    XCTAssertEqual(
      registry.quotaModelHints(preferredHub: nil).claudeDefaultDescription, "Haiku 4.5",
      "未接続時は共有キャッシュへフォールバックする")

    let newerHub = try openHub(in: registry, script: script, args: ["Opus 4.6"])
    let nonReadyPreferred = try HarnessHub.makeNew(Support.makeOptions(kind: .claude))
    nonReadyPreferred.rootSession.latestModelChoice = claudeDefaultChoice("Sonnet 4.6")
    XCTAssertEqual(
      registry.quotaModelHints(preferredHub: nonReadyPreferred).claudeDefaultDescription,
      "Sonnet 4.6", "preferredHub は非 .ready でも保持済み選択肢を他ハブより優先する")

    nonReadyPreferred.rootSession.latestModelChoice = nil
    XCTAssertEqual(
      registry.quotaModelHints(preferredHub: nonReadyPreferred).claudeDefaultDescription,
      "Opus 4.6", "preferredHub が候補空なら他稼働ハブへフォールバックする")

    nonReadyPreferred.rootSession.latestModelChoice = claudeDefaultChoice("Sonnet 4.6")
    nonReadyPreferred.prepareShutdown()
    XCTAssertEqual(
      registry.quotaModelHints(preferredHub: nonReadyPreferred).claudeDefaultDescription,
      "Opus 4.6", "closing な preferredHub は無視して他稼働ハブへフォールバックする")

    newerHub.prepareShutdown()
    XCTAssertEqual(
      registry.quotaModelHints(preferredHub: nonReadyPreferred).claudeDefaultDescription,
      "Opus 4.6", "全稼働ハブが閉じると共有キャッシュ（直近記録値）へフォールバックする")
  }
}
