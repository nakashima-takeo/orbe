import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessListModelsRuntimeTests {
  private func makeClaudeDescScript() throws -> String {
    try HarnessTestSupport.makePythonScript(
      named: "list_models_claude_desc_acp.py",
      body: """
        import json, sys
        desc = sys.argv[1]
        opts = [
          {"id": "mode", "name": "Mode", "category": "mode", "type": "select",
           "currentValue": "auto", "options": [{"value": "auto", "name": "Auto"}]},
          {"id": "model", "name": "Model", "category": "model", "type": "select",
           "currentValue": "default",
           "options": [
             {"value": "default", "name": desc, "description": desc},
             {"value": "claude-sonnet-4-6", "name": "Sonnet 4.6"}
           ]}
        ]
        def send(obj): print(json.dumps(obj), flush=True)
        for line in sys.stdin:
          msg = json.loads(line)
          m, mid = msg.get("method"), msg.get("id")
          if m == "initialize":
            caps = {"sessionCapabilities": {"resume": {}, "systemPrompt": {}}}
            send({"jsonrpc": "2.0", "id": mid,
                  "result": {"protocolVersion": 1, "agentCapabilities": caps}})
          elif m == "session/new":
            send({"jsonrpc": "2.0", "id": mid,
                  "result": {"sessionId": "s-lm", "configOptions": opts}})
          elif m == "session/set_config_option":
            send({"jsonrpc": "2.0", "id": mid, "result": {"configOptions": opts}})
          elif m == "session/prompt":
            send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}})
        """)
  }

  private func installClaudeWeeklyQuota(on runtime: HarnessRuntime) throws {
    let raw =
      #"{"pools":[{"poolId":"plan","state":"available","meters":["#
      + #"{"meterId":"five_hour","usedPercent":20,"window":"PT5H"}]},"#
      + #"{"poolId":"seven_day_opus","state":"exhausted","meters":["#
      + #"{"meterId":"seven_day_opus","usedPercent":100,"window":"P7D","status":"exceeded"}]},"#
      + #"{"poolId":"seven_day_sonnet","state":"available","meters":["#
      + #"{"meterId":"seven_day_sonnet","usedPercent":10,"window":"P7D"}]}]}"#
    let parsed = try XCTUnwrap(HarnessJSONValue.parse(line: Data(raw.utf8)))
    let status = try XCTUnwrap(HarnessACPDecode.quotaStatus(parsed))
    runtime.usageStore.handleSignal(.quotaStatusUpdated(kind: .claude, status: status))
    try runtime.configStore.setPoolReserved(true, kind: .claude, poolId: "seven_day_sonnet")
  }

  func testModelOptionsPolicyChangeDeliveredOnlyWhenEffectiveHintChanges() {
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer { runtime.finalizeForTermination() }
    var reasons: [HarnessFallbackPolicyChangeReason] = []
    runtime.onFallbackPolicyChanged = { reasons.append($0) }
    let start = runtime.policySignals.revision
    let opusChoice = HarnessModelChoice(
      configId: "model", currentValue: "default",
      options: [HarnessACPSelectOption(value: "default", name: "Default", description: "Opus 4.6")])

    _ = runtime.hubRegistry.commitModelCache(kind: .claude, choice: opusChoice, origin: .acp)
    XCTAssertEqual(reasons, [.modelOptions(.claude)])
    XCTAssertEqual(runtime.policySignals.revision, start + 1)

    _ = runtime.hubRegistry.commitModelCache(kind: .claude, choice: opusChoice, origin: .acp)
    XCTAssertEqual(reasons, [.modelOptions(.claude)], "実効ヒント不変の再保存では通知しない")
    XCTAssertEqual(runtime.policySignals.revision, start + 1)
  }

  private func listClaudeModels(
    in runtime: HarnessRuntime, workspaceId: UUID, currentHub: HarnessHub?
  ) throws -> [HarnessJSONValue] {
    let raw = try HarnessEngineTestSupport.awaitMain {
      try await runtime.listModels(
        HarnessListModelsInput(cli: .claude, refresh: false), workspaceId: workspaceId,
        currentHub: currentHub)
    }
    return try XCTUnwrap(
      HarnessJSONValue.parse(line: Data(raw.utf8))?["clis"]?.arrayValue?.first?["models"]?
        .arrayValue)
  }

  private func openClaudeHub(
    in runtime: HarnessRuntime, script: String, desc: String
  ) throws -> HarnessHub {
    try HarnessEngineTestSupport.awaitMain {
      try await runtime.hubRegistry.openNew(
        HarnessEngineTestSupport.makeOptions(
          kind: .claude,
          launcher: runtime.makeAdapterLauncher {
            var layer = SettingsLayer()
            layer[SettingKeys.harnessAdapterCommandClaude] = "'\(script)' '\(desc)'"
            return EffectiveSettings(layer)
          }))
    }
  }

  func testListModelsPrefersVerifiedChoiceOverOtherLiveAndCachedOptions() throws {
    HarnessModelProbeProviderFactory.makeOverride = { StubHarnessModelProbeProvider() }
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    let registry = runtime.hubRegistry
    defer {
      HarnessEngineTestSupport.shutdownAll(registry)
      runtime.finalizeForTermination()
    }
    let script = try makeClaudeDescScript()
    runtime.effectiveSettingsForWorkspace = { _ in
      var layer = SettingsLayer()
      layer[SettingKeys.harnessAdapterCommandClaude] = "'\(script)' 'Sonnet 4.6'"
      return EffectiveSettings(layer)
    }
    let current = try HarnessEngineTestSupport.awaitMain {
      try await registry.openNew(HarnessEngineTestSupport.makeOptions(kind: .codex))
    }
    let world = HarnessFallbackWorld(chain: [HarnessEngineTestSupport.fake(.codex)])
    world.install(on: current)
    world.exhaust(.codex)
    current.submitHuman("!say 待機")
    pumpMain(until: { HarnessAutoFallbackProbe.isWaitingRecovery(current) }, "回復待ちへの移行")
    let opus = HarnessModelChoice(
      configId: "model", currentValue: "default",
      options: [HarnessACPSelectOption(value: "default", name: "Default", description: "Opus 4.6")])
    current.recordModelChoice(
      opus, from: runtime.probeSource(for: .claude, workspaceId: current.workspaceId),
      isRecoveryVerification: true)
    let other = try openClaudeHub(in: runtime, script: script, desc: "Sonnet 4.6")
    let sonnet = try XCTUnwrap(other.modelChoice())
    try installClaudeWeeklyQuota(on: runtime)

    for source in [HarnessModelCatalogOptionSource.live, .cached] {
      if source == .cached { other.prepareShutdown(inquiryEnding: .closed) }
      let options = HarnessModelCatalog.resolveOptions(
        for: .claude, hubRegistry: registry, currentHub: current)
      XCTAssertEqual(options.source, source)
      XCTAssertEqual(options.options, HarnessModelCatalog.sanitizeOptions(from: sonnet))
      let model = try XCTUnwrap(
        listClaudeModels(in: runtime, workspaceId: current.workspaceId, currentHub: current).first)
      XCTAssertEqual(model["poolIds"], .array([.string("plan"), .string("seven_day_opus")]))
      XCTAssertEqual(model["exhausted"], .bool(true))
      XCTAssertEqual(model["reserved"], .bool(false))
    }
    let own = runtime.probeSource(for: .claude, workspaceId: current.workspaceId)
    let unrelated = HarnessProbeSource(kind: .claude, customAdapterCommand: "other")
    for target in [unrelated, own] {
      XCTAssertEqual(
        registry.commitModelCache(
          kind: .claude, choice: sonnet, origin: .acp, source: target), .saved)
      let model = try XCTUnwrap(
        listClaudeModels(in: runtime, workspaceId: current.workspaceId, currentHub: current).first)
      XCTAssertEqual(model["exhausted"], .bool(target == unrelated))
      XCTAssertEqual(model["reserved"], .bool(target == own))
    }
  }

  func testListModelsResolvesClaudeDefaultNameAndWeeklyPoolFromTheSameCommand() throws {
    let provider = StubHarnessModelProbeProvider()
    HarnessModelProbeProviderFactory.makeOverride = { provider }
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer {
      HarnessEngineTestSupport.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let ws = UUID()
    let script = try makeClaudeDescScript()
    runtime.effectiveSettingsForWorkspace = { _ in
      var layer = SettingsLayer()
      layer[SettingKeys.harnessAdapterCommandClaude] = "'\(script)' 'Opus 4.6'"
      return EffectiveSettings(layer)
    }
    provider.outcomes.set([
      .claude: .fetched(
        choice: HarnessModelChoice(
          configId: "model", currentValue: "default",
          options: [
            HarnessACPSelectOption(value: "default", name: "Default", description: "Opus 4.6"),
            HarnessACPSelectOption(value: "claude-sonnet-4-6", name: "Sonnet 4.6"),
          ]),
        origin: .acp)
    ])
    try installClaudeWeeklyQuota(on: runtime)

    let probeModels = try listClaudeModels(in: runtime, workspaceId: ws, currentHub: nil)
    XCTAssertEqual(
      probeModels.map { $0["id"] }, [.string("default"), .string("claude-sonnet-4-6")])
    XCTAssertEqual(probeModels[0]["poolIds"], .array([.string("plan"), .string("seven_day_opus")]))
    XCTAssertEqual(probeModels[0]["exhausted"], .bool(true))
    XCTAssertEqual(probeModels[0]["available"], .bool(false))
    XCTAssertEqual(
      probeModels[1]["poolIds"], .array([.string("plan"), .string("seven_day_sonnet")]))
    XCTAssertEqual(probeModels[1]["reserved"], .bool(true))

    let sonnetHub = try openClaudeHub(in: runtime, script: script, desc: "Sonnet 4.6")
    _ = try openClaudeHub(in: runtime, script: script, desc: "Opus 4.6")

    let hubDefault = try XCTUnwrap(
      try listClaudeModels(in: runtime, workspaceId: ws, currentHub: sonnetHub).first)
    XCTAssertEqual(hubDefault["name"], .string("Opus 4.6"))
    XCTAssertEqual(hubDefault["poolIds"], .array([.string("plan"), .string("seven_day_opus")]))
    XCTAssertEqual(hubDefault["reserved"], .bool(false))
    XCTAssertEqual(hubDefault["exhausted"], .bool(true))

    runtime.effectiveSettingsForWorkspace = { _ in
      var layer = SettingsLayer()
      layer[SettingKeys.harnessAdapterCommandClaude] = "'\(script)' 'Sonnet 4.6'"
      return EffectiveSettings(layer)
    }
    let own = try XCTUnwrap(
      try listClaudeModels(in: runtime, workspaceId: ws, currentHub: sonnetHub).first)
    XCTAssertEqual(own["name"], .string("Sonnet 4.6"))
    XCTAssertEqual(own["poolIds"], .array([.string("plan"), .string("seven_day_sonnet")]))
    XCTAssertEqual(own["reserved"], .bool(true))
    XCTAssertEqual(own["exhausted"], .bool(false))
  }
}
