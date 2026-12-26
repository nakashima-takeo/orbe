import Darwin
import Foundation
import Observation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessHubRegistryQuotaHintsTests {
  private func shutdown(_ hub: HarnessHub, in registry: HarnessHubRegistry) {
    if let task = registry.beginShutdown(hub: hub) {
      Support.awaitMainVoid { await task.value }
    }
  }

  private func makeSignalPipe() throws -> String {
    let path = TestScratch.caseDir.appendingPathComponent("desc-\(UUID().uuidString).fifo").path
    XCTAssertEqual(mkfifo(path, 0o600), 0)
    return path
  }

  private func sendPipeLine(_ line: String, to path: String) throws {
    let fd = open(path, O_RDWR)
    XCTAssertGreaterThanOrEqual(fd, 0)
    defer { close(fd) }
    let bytes = Array("\(line)\n".utf8)
    _ = bytes.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
  }

  func testAdapterChangeResetsObservedHintBeforeRevisionAndNotifiesOnReverification() throws {
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    let registry = runtime.hubRegistry
    defer {
      Support.shutdownAll(registry)
      runtime.finalizeForTermination()
    }
    let script = try makeHintACPAdapterScript()
    _ = try openHub(in: registry, script: script, args: ["Sonnet 4.6"])
    let hub = try Support.awaitMain {
      try await registry.openNew(Support.makeOptions(kind: .codex))
    }
    let forward = try XCTUnwrap(registry.onQuotaModelHintsChanged)
    var emitted: [HarnessAgentKind] = []
    registry.onQuotaModelHintsChanged = { kind in
      emitted.append(kind)
      forward(kind)
    }
    let start = runtime.policySignals.revision
    let opus = claudeDefaultChoice("Opus 4.6")
    hub.recordModelChoice(opus, for: .claude, isRecoveryVerification: true)
    XCTAssertEqual(registry.quotaModelHints(preferredHub: hub).claudeDefaultDescription, "Opus 4.6")
    XCTAssertEqual(emitted, [.claude])
    XCTAssertEqual(runtime.policySignals.revision, start + 1)

    let hintAtRevision = LockedBox<String?>(nil)
    withObservationTracking {
      _ = runtime.policySignals.revision
    } onChange: {
      MainActor.assumeIsolated {
        hintAtRevision.set(registry.quotaModelHints(preferredHub: hub).claudeDefaultDescription)
      }
    }
    runtime.notifyFallbackPolicyChanged(.adapterConfiguration([.claude]))
    XCTAssertEqual(hintAtRevision.get(), "Sonnet 4.6")
    XCTAssertNil(hub.verifiedModelChoice(for: .claude))
    XCTAssertEqual(
      registry.quotaModelHints(preferredHub: hub).claudeDefaultDescription, "Sonnet 4.6")
    XCTAssertEqual(emitted, [.claude])
    XCTAssertEqual(runtime.policySignals.revision, start + 2)

    hub.recordModelChoice(opus, for: .claude, isRecoveryVerification: true)
    XCTAssertEqual(registry.quotaModelHints(preferredHub: hub).claudeDefaultDescription, "Opus 4.6")
    XCTAssertEqual(emitted, [.claude, .claude])
    XCTAssertEqual(runtime.policySignals.revision, start + 3)
  }

  func testQuotaModelHintsObservationEmitsOnGlobalPerHubAndShutdownChangesOnly() throws {
    let registry = HarnessHubRegistry(store: nil)
    defer { Support.shutdownAll(registry) }
    let script = try makeHintACPAdapterScript()
    let fifo = try makeSignalPipe()

    var emitted: [HarnessAgentKind] = []
    registry.onQuotaModelHintsChanged = { emitted.append($0) }

    let opusCache = claudeDefaultChoice("Opus 4.6")
    XCTAssertEqual(
      registry.commitModelCache(kind: .claude, choice: opusCache, origin: .acp), .saved)
    XCTAssertEqual(emitted, [.claude], "キャッシュ経由のグローバルヒント変化で発火する")

    let extraOptionSameHint = HarnessModelChoice(
      configId: "model", currentValue: "default",
      options: opusCache.options + [
        HarnessACPSelectOption(value: "haiku", name: "Haiku", description: "Fast")
      ])
    XCTAssertEqual(
      registry.commitModelCache(kind: .claude, choice: opusCache, origin: .acp), .saved)
    XCTAssertEqual(
      registry.commitModelCache(kind: .claude, choice: extraOptionSameHint, origin: .acp), .saved)
    XCTAssertEqual(
      registry.commitModelCache(
        kind: .codex, choice: claudeDefaultChoice("Sonnet 4.6"), origin: .acp),
      .saved)
    XCTAssertEqual(emitted, [.claude], "実効ヒント不変の再保存・他選択肢増減・codex 更新では発火しない")

    let olderHub = try openHub(in: registry, script: script, args: ["Sonnet 4.6", fifo])
    XCTAssertEqual(emitted.count, 2, "グローバルヒントが Sonnet 4.6 へ変わり発火する")

    let newerHub = try openHub(in: registry, script: script, args: ["Opus 4.6"])
    newerHub.submitHuman("bump")
    Support.waitForOutcomes(in: newerHub, sessionId: "s1", atLeast: 1)
    XCTAssertGreaterThan(newerHub.updatedAt, olderHub.updatedAt)
    XCTAssertEqual(emitted.count, 3)

    let countBeforePerHub = emitted.count
    try sendPipeLine("Haiku 4.5", to: fifo)
    pumpMain(
      until: {
        registry.cachedModelChoice(for: .claude)?.options.first?.description == "Haiku 4.5"
      },
      "config_option_update が MainActor のセッション更新まで届く")
    XCTAssertGreaterThan(newerHub.updatedAt, olderHub.updatedAt)
    XCTAssertEqual(registry.quotaModelHints(preferredHub: nil).claudeDefaultDescription, "Opus 4.6")
    XCTAssertEqual(
      registry.quotaModelHints(preferredHub: olderHub).claudeDefaultDescription, "Haiku 4.5")
    XCTAssertEqual(
      emitted.count, countBeforePerHub + 1, "グローバル不変でも稼働ハブ個別の実効ヒント変化で発火する")

    let countBeforeOlderShutdown = emitted.count
    shutdown(olderHub, in: registry)
    XCTAssertEqual(
      emitted.count, countBeforeOlderShutdown, "残存ハブとグローバルに影響しない古いハブのシャットダウンでは発火しない")

    let countBeforeNewerShutdown = emitted.count
    shutdown(newerHub, in: registry)
    XCTAssertEqual(
      registry.quotaModelHints(preferredHub: nil).claudeDefaultDescription, "Haiku 4.5")
    XCTAssertEqual(
      emitted.count, countBeforeNewerShutdown + 1, "シャットダウンでグローバル実効ヒントが変わると発火する")
  }
}
