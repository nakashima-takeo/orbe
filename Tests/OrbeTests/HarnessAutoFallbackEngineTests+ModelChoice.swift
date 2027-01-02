import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAutoFallbackEngineTests {
  func testEmptyModelOptionsPreserveAutomaticAndManualChoices() throws {
    let folder = TestScratch.caseDir.appendingPathComponent("model-cache")
    let store = HarnessConversationStore.open(folder: folder)
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { if registry.hasAnyLiveEntries { Support.shutdownAll(registry) } }
    let script = try makeClaudeDefaultQuotaScript()
    let reset = iso8601String(HarnessFallbackFixtures.now.addingTimeInterval(900))
    let hub = try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(
          kind: .claude, model: "default",
          launcher: { _ in
            HarnessAdapterCommand(
              executable: script, arguments: ["Opus 4.6", reset, "10", "", "empty-choices"])
          }))
    }
    let sonnet = "claude-sonnet-4-6"
    let initial = try XCTUnwrap(hub.modelChoice())
    let result = try Support.awaitMain {
      await hub.executeAutoModelSwitch(hub.rootSession, model: sonnet, trigger: .poolReserved)
    }
    XCTAssertEqual(result, .switched)
    XCTAssertEqual(hub.rootSession.connection?.modelChoice()?.options, [])
    XCTAssertEqual(hub.modelChoice()?.currentValue, sonnet)
    XCTAssertEqual(hub.modelChoice()?.options, initial.options)
    XCTAssertEqual(registry.cachedModelChoice(for: .claude)?.options, initial.options)
    let manual = try Support.awaitMain { await hub.setModel("default", origin: .manual) }
    XCTAssertEqual(manual, .switched("default"))
    XCTAssertEqual(hub.modelChoice(), initial)
    XCTAssertEqual(Probe.modelSwitches(hub).map(\.options), [initial.options, initial.options])
    var sourceChanges = 0
    hub.onQuotaModelHintsSourceChanged = { sourceChanges += 1 }
    let empty = HarnessModelChoice(configId: "model", currentValue: "default", options: [])
    hub.recordModelChoice(empty, from: .init(kind: .claude, customAdapterCommand: nil))
    XCTAssertEqual(sourceChanges, 1)
    XCTAssertEqual(store.modelChoice(for: .claude), initial)
    XCTAssertEqual(registry.cachedModelChoice(for: .claude), initial)
    Support.shutdownAll(registry)
    let hints = registry.quotaModelHints()
    XCTAssertEqual(hints.claudeDefaultDescription, "Opus 4.6")
    let policy = HarnessFallbackFixtures.policy(
      reserved: [.init(kind: .claude, poolId: "seven_day_opus")], modelHints: hints)
    XCTAssertTrue(
      HarnessFallbackEvaluator.evaluate(kind: .claude, model: "default", policy: policy).isReserved)
    store.close()
    let reopened = HarnessConversationStore.open(folder: folder)
    defer { reopened.close() }
    XCTAssertEqual(reopened.modelChoice(for: .claude), initial)
  }
}
