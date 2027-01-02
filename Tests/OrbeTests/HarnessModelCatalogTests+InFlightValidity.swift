import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessModelCatalogTests {
  private func makeGatedFakeACPWrapper(
    named name: String, gatePath: String, extraArgs: [String]
  ) throws -> String {
    let dir = TestScratch.caseDir.appendingPathComponent("gated-bin", isDirectory: true)
    let args = extraArgs.map { "'\($0.replacingLiteral("'", with: "'\\''"))'" }.joined(
      separator: " ")
    let body = """
      #!/bin/sh
      : > '\(gatePath)'
      while [ -f '\(gatePath)' ]; do /bin/sleep 0.01; done
      exec '\(HarnessTestSupport.fakeACPPath)' \(args) "$@"
      """
    return try HarnessAdapterTestSupport.makeExecutable(in: dir, name: name, body: body).path
  }

  private func makeGatedClaudeQuotaScript(gatePath: String) throws -> String {
    try HarnessTestSupport.makePythonScript(
      named: "in_flight_recovery_claude.py",
      body: """
        import json, sys, time
        from pathlib import Path
        gate = Path('\(gatePath)')
        opts = [
          {"id": "mode", "name": "Mode", "category": "mode", "type": "select",
           "currentValue": "auto", "options": [{"value": "auto", "name": "Auto"}]},
          {"id": "model", "name": "Model", "category": "model", "type": "select",
           "currentValue": "default",
           "options": [
             {"value": "default", "name": "Default", "description": "Opus 4.6"},
             {"value": "claude-sonnet-4-6", "name": "Sonnet 4.6"}
           ]}
        ]
        quota = {
          "pools": [
            {"poolId": "plan", "state": "available", "meters": [
              {"meterId": "five_hour", "usedPercent": 10, "window": "PT5H"}
            ]},
            {"poolId": "seven_day_opus", "label": "Opus", "state": "exhausted", "meters": [
              {"meterId": "seven_day_opus", "usedPercent": 100, "window": "P7D",
               "status": "exceeded"}
            ]}
          ]
        }
        def send(obj): print(json.dumps(obj), flush=True)
        for line in sys.stdin:
          msg = json.loads(line)
          m, mid = msg.get("method"), msg.get("id")
          if m == "initialize":
            send({"jsonrpc": "2.0", "id": mid, "result": {
              "protocolVersion": 1,
              "agentCapabilities": {"sessionCapabilities": {"resume": {}, "systemPrompt": {}},
                                    "quota": {}}}})
          elif m in ("session/new", "session/resume"):
            send({"jsonrpc": "2.0", "id": mid, "result": {"sessionId": "s-cl", "configOptions": opts}})
          elif m == "quota/status":
            gate.touch()
            while gate.exists(): time.sleep(0.005)
            send({"jsonrpc": "2.0", "id": mid, "result": quota})
          elif m == "session/prompt":
            send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}})
        """)
  }

  func testInFlightConnectAndHandoffExpireCacheValidityWithoutRevivalOrLeak() throws {
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer {
      HarnessEngineTestSupport.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    try assertInFlightInitialConnectExpiresCacheValidity(in: runtime)
    try assertInFlightCrossKindHandoffExpiresCacheValidity(in: runtime)
  }

  private func assertInFlightInitialConnectExpiresCacheValidity(
    in runtime: HarnessRuntime
  ) throws {
    let (wsA, wsB, wsC) = (UUID(), UUID(), UUID())
    let gate = TestScratch.caseDir.appendingPathComponent("connect-gate")
    defer { try? FileManager.default.removeItem(at: gate) }
    let cmd = "gated-codex-connect"
    let wrapper = try makeGatedFakeACPWrapper(
      named: "connect-codex", gatePath: gate.path,
      extraArgs: [
        "--cli-style", "codex", "--add-model", "gpt-a",
        "--efforts-json", "{\"gpt-a\":{\"values\":[\"low\",\"high\"]}}",
      ])
    let adapter = HarnessAdapterCommand(
      executable: wrapper, arguments: [], customAdapterCommand: cmd)

    let openTask = Task { @MainActor in
      try await runtime.hubRegistry.openNew(
        HarnessEngineTestSupport.makeOptions(
          workspaceId: wsB, kind: .codex, model: "gpt-a", launcher: { _ in adapter }))
    }
    pumpMain(until: { FileManager.default.fileExists(atPath: gate.path) })

    runtime.invalidateAdapterConfiguration(
      for: .codex,
      scope: .globalCommand(
        affectedWorkspaces: [wsA], retainedWorkspaces: [], affectsFront: true,
        commands: .matching(cmd)))
    try FileManager.default.removeItem(at: gate)

    let hubB = try HarnessEngineTestSupport.awaitMain { try await openTask.value }
    let conn = try XCTUnwrap(hubB.rootSession.connection)
    XCTAssertTrue(conn.cacheValidity.isEmpty)
    for ws in [wsA, wsB, wsC] {
      let source = runtime.probeSource(for: .codex, workspaceId: ws, customAdapterCommand: cmd)
      XCTAssertNil(runtime.hubRegistry.cachedModelChoice(for: .codex, validFor: source))
      XCTAssertNil(runtime.effortCatalog.candidates(for: source, model: "gpt-a"))
    }
    XCTAssertEqual(
      runtime.effortCatalog.connectedCandidates(for: conn.probeSource, model: "gpt-a")?
        .options.map(\.value),
      ["low", "high"])

    HarnessEngineTestSupport.awaitMainVoid {
      await runtime.hubRegistry.shutdown(conversationId: hubB.conversationId)
    }
    XCTAssertNil(runtime.effortCatalog.connectedCandidates(for: conn.probeSource, model: "gpt-a"))
  }

  private func assertInFlightCrossKindHandoffExpiresCacheValidity(
    in runtime: HarnessRuntime
  ) throws {
    let (wsA, wsB, wsC) = (UUID(), UUID(), UUID())
    let gate = TestScratch.caseDir.appendingPathComponent("handoff-gate")
    defer { try? FileManager.default.removeItem(at: gate) }
    let codexCmd = "gated-codex-handoff"
    let wrapper = try makeGatedFakeACPWrapper(
      named: "handoff-codex", gatePath: gate.path,
      extraArgs: [
        "--cli-style", "codex", "--add-model", "gpt-h",
        "--efforts-json", "{\"gpt-h\":{\"values\":[\"medium\",\"xhigh\"]}}",
      ])
    let claudeAdapter = HarnessAdapterCommand(
      executable: HarnessTestSupport.fakeACPPath, arguments: ["--cli-style", "claude"],
      customAdapterCommand: "handoff-claude")
    let codexAdapter = HarnessAdapterCommand(
      executable: wrapper, arguments: [], customAdapterCommand: codexCmd)
    let hubB = try HarnessEngineTestSupport.awaitMain {
      try await runtime.hubRegistry.openNew(
        HarnessEngineTestSupport.makeOptions(
          workspaceId: wsB, kind: .claude,
          launcher: { kind in kind == .claude ? claudeAdapter : codexAdapter }))
    }

    let handoffTask = Task { @MainActor in
      await hubB.handoffRoot(to: .codex, model: .explicit("gpt-h"), origin: .manual)
    }
    pumpMain(until: { FileManager.default.fileExists(atPath: gate.path) })

    runtime.invalidateAdapterConfiguration(
      for: .codex,
      scope: .globalCommand(
        affectedWorkspaces: [wsA], retainedWorkspaces: [wsB], affectsFront: true,
        commands: .matching(codexCmd)))
    try FileManager.default.removeItem(at: gate)

    let result = try HarnessEngineTestSupport.awaitMain { await handoffTask.value }
    XCTAssertEqual(result, .switched(kind: .codex, model: "gpt-h"))
    XCTAssertEqual(hubB.rootSession.connection?.cacheValidity, .only([wsB]))
    let sourceA = runtime.probeSource(for: .codex, workspaceId: wsA, customAdapterCommand: codexCmd)
    let sourceB = runtime.probeSource(for: .codex, workspaceId: wsB, customAdapterCommand: codexCmd)
    let sourceC = runtime.probeSource(for: .codex, workspaceId: wsC, customAdapterCommand: codexCmd)
    XCTAssertNil(runtime.hubRegistry.cachedModelChoice(for: .codex, validFor: sourceA))
    XCTAssertNil(runtime.hubRegistry.cachedModelChoice(for: .codex, validFor: sourceC))
    XCTAssertEqual(
      runtime.hubRegistry.cachedModelChoice(for: .codex, validFor: sourceB)?.currentValue, "gpt-h")
    XCTAssertNil(runtime.effortCatalog.candidates(for: sourceA, model: "gpt-h"))
    XCTAssertEqual(
      runtime.effortCatalog.candidates(for: sourceB, model: "gpt-h")?.options.map(\.value),
      ["medium", "xhigh"])
  }

  private struct RecoveryVerificationCase {
    let wsA: UUID
    let wsB: UUID
    let wsC: UUID
    let cmd: String
    let scope: HarnessAdapterInvalidationScope
    let retainsWsB: Bool
  }

  func testInFlightRecoveryVerificationTracksValidityAndPreservesRetainedVerifiedChoice() throws {
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer {
      HarnessEngineTestSupport.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let (wsA, wsB, wsC) = (UUID(), UUID(), UUID())
    let cmd = "recovery-claude"
    try assertRecoveryVerificationValidity(
      in: runtime,
      testCase: RecoveryVerificationCase(
        wsA: wsA, wsB: wsB, wsC: wsC, cmd: cmd,
        scope: .globalCommand(
          affectedWorkspaces: [wsA], retainedWorkspaces: [wsB], affectsFront: true,
          commands: .matching(cmd)),
        retainsWsB: true))
    try assertRecoveryVerificationValidity(
      in: runtime,
      testCase: RecoveryVerificationCase(
        wsA: wsA, wsB: wsB, wsC: wsC, cmd: "recovery-claude-expired",
        scope: .globalCommand(
          affectedWorkspaces: [wsA], retainedWorkspaces: [], affectsFront: true,
          commands: .matching("recovery-claude-expired")),
        retainsWsB: false))
  }

  private func assertRecoveryVerificationValidity(
    in runtime: HarnessRuntime, testCase: RecoveryVerificationCase
  ) throws {
    let gate = TestScratch.caseDir.appendingPathComponent("verify-gate-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: gate) }
    let script = try makeGatedClaudeQuotaScript(gatePath: gate.path)
    let codexAdapter = HarnessAdapterCommand(
      executable: HarnessTestSupport.fakeACPPath, arguments: ["--cli-style", "codex"],
      customAdapterCommand: "recovery-codex")
    let claudeAdapter = HarnessAdapterCommand(
      executable: script, arguments: [], customAdapterCommand: testCase.cmd)
    runtime.effectiveSettingsForWorkspace = { _ in
      var layer = SettingsLayer()
      layer[SettingKeys.harnessAdapterCommandClaude] = testCase.cmd
      layer[SettingKeys.harnessAdapterCommandCodex] = "recovery-codex"
      return EffectiveSettings(layer)
    }
    let hubB = try HarnessEngineTestSupport.awaitMain {
      try await runtime.hubRegistry.openNew(
        HarnessEngineTestSupport.makeOptions(
          workspaceId: testCase.wsB, kind: .codex,
          launcher: { kind in kind == .codex ? codexAdapter : claudeAdapter }))
    }
    defer {
      HarnessEngineTestSupport.awaitMainVoid {
        await runtime.hubRegistry.shutdown(conversationId: hubB.conversationId)
      }
    }
    let candidate = HarnessFallbackCandidate(kind: .claude, model: "default")
    let world = HarnessFallbackWorld(chain: [candidate])
    world.install(on: hubB)
    world.exhaust(.codex)
    world.exhaust(.claude)
    hubB.showRootExhaustedStopBanner(
      .init(candidates: [.init(kind: .claude, model: "default", reason: .poolReserved)]))
    let verifier = hubB.makeQuotaVerifier(
      candidate, for: hubB.rootSession, recoveryGeneration: nil,
      adapterGeneration: hubB.adapterConfigurationGenerations[.claude] ?? 0)
    let verifyTask = Task { @MainActor in
      await hubB.switchSession(
        hubB.rootSession,
        to: .init(
          candidate: candidate, trigger: .quotaExhausted,
          meta: .init(
            poolLabel: nil, thresholdPercent: nil, resetAtMs: nil, recoveredFromWait: true,
            candidateRank: nil),
          budget: nil, recoveryGeneration: nil, quotaVerifier: verifier))
    }
    pumpMain(until: { FileManager.default.fileExists(atPath: gate.path) })
    runtime.invalidateAdapterConfiguration(for: .claude, scope: testCase.scope)
    try FileManager.default.removeItem(at: gate)
    let outcome = try HarnessEngineTestSupport.awaitMain { await verifyTask.value }
    XCTAssertEqual(outcome, .notSelected)
    assertRecoveryVerificationOutcome(in: runtime, hubB: hubB, testCase: testCase)
  }

  private func assertRecoveryVerificationOutcome(
    in runtime: HarnessRuntime, hubB: HarnessHub, testCase: RecoveryVerificationCase
  ) {
    let sourceA = runtime.probeSource(
      for: .claude, workspaceId: testCase.wsA, customAdapterCommand: testCase.cmd)
    let sourceB = runtime.probeSource(
      for: .claude, workspaceId: testCase.wsB, customAdapterCommand: testCase.cmd)
    let sourceC = runtime.probeSource(
      for: .claude, workspaceId: testCase.wsC, customAdapterCommand: testCase.cmd)
    let connProbeSource = HarnessProbeSource(kind: .claude, customAdapterCommand: testCase.cmd)
    XCTAssertNil(runtime.hubRegistry.cachedModelChoice(for: .claude, validFor: sourceA))
    XCTAssertNil(runtime.hubRegistry.cachedModelChoice(for: .claude, validFor: sourceC))
    if testCase.retainsWsB {
      XCTAssertNotNil(runtime.hubRegistry.cachedModelChoice(for: .claude, validFor: sourceB))
      XCTAssertEqual(
        hubB.verifiedModelChoice(for: .claude, validFor: sourceB)?.options.first?.description,
        "Opus 4.6")
      XCTAssertEqual(
        hubB.verifiedModelChoice(for: .claude, validFor: connProbeSource)?.options.first?
          .description,
        "Opus 4.6")
      XCTAssertEqual(
        runtime.hubRegistry.launchModelHints(for: sourceB, hub: hubB),
        HarnessQuotaModelHints(claudeDefaultDescription: "Opus 4.6"))
      hubB.clearVerifiedModelChoice(for: .claude, matching: connProbeSource)
      XCTAssertNil(hubB.verifiedModelChoice(for: .claude, validFor: sourceB))
    } else {
      XCTAssertNil(runtime.hubRegistry.cachedModelChoice(for: .claude, validFor: sourceB))
      XCTAssertNil(hubB.verifiedModelChoice(for: .claude, validFor: sourceB))
      XCTAssertNil(hubB.verifiedModelChoice(for: .claude, validFor: connProbeSource))
    }
  }
}
