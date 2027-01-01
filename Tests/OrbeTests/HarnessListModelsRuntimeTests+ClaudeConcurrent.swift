import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessListModelsRuntimeTests {
  func testAgentUsesReservedClaudeWeeklyPoolFromItsOwnConcurrentResponse() throws {
    typealias Support = HarnessEngineTestSupport
    let provider = StubHarnessModelProbeProvider()
    HarnessModelProbeProviderFactory.makeOverride = { provider }
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    let gate = AsyncGate()
    defer {
      gate.release()
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let workspace = UUID()
    let log = HarnessRequestLog()
    let base = "'\(HarnessTestSupport.fakeACPPath)' --cli-style claude --add-model default "
    let first = base + log.launchArguments.map(ShellWord.quoted).joined(separator: " ")
    let second = base + "--add-model other"
    runtime.effectiveSettingsForWorkspace = { id in
      var layer = SettingsLayer()
      layer[SettingKeys.harnessAdapterCommandClaude] = id == workspace ? first : second
      layer[SettingKeys.harnessAdapterCommandCodex] =
        "'\(HarnessTestSupport.fakeACPPath)' --cli-style codex"
      return EffectiveSettings(layer)
    }
    try runtime.configStore.setPoolReserved(true, kind: .claude, poolId: "seven_day_sonnet")
    let parent = try HarnessAgyConversationCommands().open(
      in: runtime, workspace: workspace, kind: .codex)
    func offered(_ name: String) -> HarnessModelProbeOutcome {
      .fetched(
        choice: .init(
          configId: "model", currentValue: "default",
          options: [.init(value: "default", name: name, description: name)]), origin: .acp)
    }
    provider.gates.set([gate])
    let other = Task { @MainActor in
      await runtime.modelProbeStore.fetchModels(
        for: .claude, customAdapterCommand: second, condition: .always)
    }
    pumpMain(until: { gate.hasEntered })
    let probe = try XCTUnwrap(parent.agentModelOptionsProbe)
    provider.outcomes.set([.claude: offered("Sonnet 4.6")])
    parent.agentModelOptionsProbe = { kind, condition in
      let response = await probe(kind, condition)
      provider.outcomes.set([.claude: offered("Opus 4.6")])
      gate.release()
      _ = await other.value
      return response
    }
    let input = try Support.toolLine(
      "Agent", ["cli": "claude", "model": "default", "prompt": "!say 依頼"])
    parent.submitHuman(input)
    Support.waitForOutcomes(in: parent, atLeast: 1)
    XCTAssertEqual(provider.calls.get().map(\.command), [second, first])
    XCTAssertNil(parent.sessionSnapshot(id: "s2"))
    XCTAssertTrue(log.sent.isEmpty)
    try runtime.configStore.setPoolReserved(false, kind: .claude, poolId: "seven_day_sonnet")
    provider.outcomes.set([.claude: offered("Sonnet 4.6")])
    parent.submitHuman(input)
    Support.waitForOutcomes(in: parent, atLeast: 2)
    guard parent.sessionSnapshot(id: "s2") != nil else { return XCTFail("温存解除後の委譲") }
    Support.waitForOutcomes(in: parent, sessionId: "s2", atLeast: 1)
    XCTAssertEqual(log.sent.filter { $0 == "session/prompt" }.count, 1)
  }
}
