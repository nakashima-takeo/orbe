import Darwin
import Foundation
import Observation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessHubRegistryQuotaHintsTests {
  func testClaudeDefaultWeeklyPoolIdentityControlsPolicyRevisionAndNotification() {
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer { runtime.finalizeForTermination() }
    let registry = runtime.hubRegistry
    var reasons: [HarnessFallbackPolicyChangeReason] = []
    runtime.onFallbackPolicyChanged = { reasons.append($0) }
    let start = runtime.policySignals.revision
    for description in [
      "Opus 4.6", "opus 4.6", "Claude Opus 4.6 · Most capable", "claude-opus-4-6",
      "Opus 4.7 · Alternative to Sonnet",
      "Opus", "Opusを使用", "Opus", "Opusを使用（Sonnet との比較）",
    ] {
      XCTAssertEqual(
        registry.commitModelCache(
          kind: .claude, choice: claudeDefaultChoice(description), origin: .acp), .saved)
      let hints = registry.quotaModelHints()
      XCTAssertEqual(hints.claudeDefaultDescription, description)
      XCTAssertTrue(
        HarnessQuotaPool.matchesPool(
          kind: .claude, poolId: "seven_day_opus", model: "default", hints: hints))
      XCTAssertFalse(
        HarnessQuotaPool.matchesPool(
          kind: .claude, poolId: "seven_day_sonnet", model: "default", hints: hints))
      XCTAssertEqual(reasons, [.modelOptions(.claude)])
      XCTAssertEqual(runtime.policySignals.revision, start + 1)
    }
    XCTAssertEqual(
      registry.commitModelCache(
        kind: .claude, choice: claudeDefaultChoice("Sonnet 4.6"), origin: .acp), .saved)
    XCTAssertEqual(reasons, [.modelOptions(.claude), .modelOptions(.claude)])
    XCTAssertEqual(runtime.policySignals.revision, start + 2)
  }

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

  private func sendModelUpdate(
    current: String, description: String?, to path: String
  ) throws {
    let options = description.map { [["value": "default", "name": "Default", "description": $0]] }
    let model: [String: Any] = [
      "id": "model", "category": "model", "type": "select",
      "currentValue": current, "options": options ?? [],
    ]
    let data = try JSONSerialization.data(withJSONObject: [model])
    try sendPipeLine(XCTUnwrap(String(data: data, encoding: .utf8)), to: path)
  }

  func testConfigUpdateWithEmptyOptionsPreservesLiveDefaultQuota() throws {
    let registry = HarnessHubRegistry()
    defer { Support.shutdownAll(registry) }
    let fifo = try makeSignalPipe()
    let hub = try openHub(
      in: registry, script: makeHintACPAdapterScript(), args: ["Opus 4.6", fifo])
    let session = hub.rootSession
    let initial = try XCTUnwrap(session.latestModelChoice)
    for current in ["claude-sonnet-4-6", "default"] {
      try sendModelUpdate(current: current, description: nil, to: fifo)
      pumpMain(until: { session.currentModel == current }, "選択肢を省略したモデル更新")
      XCTAssertEqual(session.connection?.modelChoice()?.options, [])
      XCTAssertEqual(session.latestModelChoice?.options, initial.options)
      XCTAssertEqual(registry.liveModelChoice(for: .claude)?.options, initial.options)
      XCTAssertEqual(registry.cachedModelChoice(for: .claude)?.currentValue, current)
    }
    let hints = registry.quotaModelHints(preferredHub: hub)
    XCTAssertEqual(hints.claudeDefaultDescription, "Opus 4.6")
    let quota = HarnessFallbackFixtures.quota(
      .claude, pools: [HarnessFallbackFixtures.pool("seven_day_opus", weekly: 100)])
    let policy = HarnessFallbackFixtures.policy(
      reserved: [.init(kind: .claude, poolId: "seven_day_opus")],
      quotas: [quota], modelHints: hints)
    let current = hub.evaluateCurrent(session, policy: policy)
    XCTAssertTrue(current.isReserved)
    XCTAssertEqual(current.exhaustedPools.map(\.id), ["seven_day_opus"])
  }

  func testConfigUpdateWithInvalidCurrentKeepsModelAndRefreshesOptions() throws {
    let registry = HarnessHubRegistry()
    defer { Support.shutdownAll(registry) }
    let fifo = try makeSignalPipe()
    let hub = try openHub(
      in: registry, script: makeHintACPAdapterScript(), args: ["Opus 4.6", fifo])
    let session = hub.rootSession
    for (value, description) in [("", "Sonnet 4.6"), (" default ", "Opus 4.7")] {
      try sendModelUpdate(current: value, description: description, to: fifo)
      pumpMain(
        until: { session.latestModelChoice?.options.first?.description == description },
        "現在値が不正な通知の選択肢更新")
      let expected = claudeDefaultChoice(description)
      XCTAssertEqual(session.currentModel, "default")
      XCTAssertEqual(session.latestModelChoice, expected)
      XCTAssertEqual(hub.modelChoice(), expected)
      XCTAssertEqual(registry.cachedModelChoice(for: .claude), expected)
      XCTAssertEqual(
        registry.quotaModelHints(preferredHub: hub).claudeDefaultDescription, description)
    }
  }

  func testConfigUpdateWithoutPriorChoiceUsesOnlyValidFields() throws {
    let registry = HarnessHubRegistry()
    defer { Support.shutdownAll(registry) }
    let hub = try openHub(in: registry, script: makeHintACPAdapterScript(), args: ["empty"])
    let session = hub.rootSession
    let events = session.makeACPEvents(token: session.connectionToken)
    func update(_ current: String, options: [HarnessACPSelectOption] = []) {
      events.onUpdate(
        .configOptionUpdate([
          .init(
            id: "model", name: "Model", category: "model", currentValue: current, options: options)
        ]))
    }
    var changes = 0
    hub.onQuotaModelHintsSourceChanged = { changes += 1 }
    update("")
    XCTAssertNil(session.latestModelChoice)
    XCTAssertEqual(changes, 0)
    update("default")
    XCTAssertEqual(session.latestModelChoice?.currentValue, "default")
    XCTAssertEqual(session.currentModel, "default")
    events.onUpdate(.configOptionUpdate([]))
    XCTAssertNil(session.latestModelChoice)
    let choice = claudeDefaultChoice("Opus 4.6")
    update(" ", options: choice.options)
    XCTAssertEqual(session.latestModelChoice, choice)
    XCTAssertEqual(registry.cachedModelChoice(for: .claude), choice)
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
    let world = HarnessFallbackWorld(chain: [HarnessEngineTestSupport.fake(.codex)])
    world.install(on: hub)
    world.exhaust(.codex)
    hub.submitHuman("!say 待機")
    pumpMain(until: { HarnessAutoFallbackProbe.isWaitingRecovery(hub) }, "回復待ちへの移行")
    let forward = try XCTUnwrap(registry.onQuotaModelHintsChanged)
    var emitted: [HarnessAgentKind] = []
    registry.onQuotaModelHintsChanged = { kind, ids in
      emitted.append(kind)
      forward(kind, ids)
    }
    let start = runtime.policySignals.revision
    let opus = claudeDefaultChoice("Opus 4.6")
    hub.recordModelChoice(
      opus, from: .init(kind: .claude, customAdapterCommand: nil), isRecoveryVerification: true)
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

    hub.recordModelChoice(
      opus, from: .init(kind: .claude, customAdapterCommand: nil), isRecoveryVerification: true)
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
    registry.onQuotaModelHintsChanged = { kind, _ in emitted.append(kind) }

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
    XCTAssertEqual(emitted.count, 3)

    let countBeforeUpdate = emitted.count
    try sendPipeLine("Haiku 4.5", to: fifo)
    pumpMain(
      until: {
        registry.cachedModelChoice(for: .claude)?.options.first?.description == "Haiku 4.5"
      },
      "config_option_update が MainActor のセッション更新まで届く")
    XCTAssertEqual(registry.quotaModelHints().claudeDefaultDescription, "Haiku 4.5")
    XCTAssertEqual(
      registry.quotaModelHints(preferredHub: newerHub).claudeDefaultDescription, "Opus 4.6")
    XCTAssertEqual(emitted.count, countBeforeUpdate + 1)

    try sendPipeLine("empty", to: fifo)
    pumpMain(until: { olderHub.modelChoice() == nil }, "モデル選択肢の消失")
    XCTAssertEqual(registry.quotaModelHints().claudeDefaultDescription, "Opus 4.6")
    XCTAssertEqual(emitted.count, countBeforeUpdate + 2)

    shutdown(olderHub, in: registry)
    XCTAssertEqual(emitted.count, countBeforeUpdate + 2)

    let countBeforeNewerShutdown = emitted.count
    shutdown(newerHub, in: registry)
    XCTAssertEqual(
      registry.quotaModelHints(preferredHub: nil).claudeDefaultDescription, "Haiku 4.5")
    XCTAssertEqual(
      emitted.count, countBeforeNewerShutdown + 1, "シャットダウンでグローバル実効ヒントが変わると発火する")
  }

  func testFailedModelCacheWriteStillPublishesLatestLiveClaudeChoice() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { Support.shutdownAll(registry) }
    let script = try makeHintACPAdapterScript()
    let first = try openHub(in: registry, script: script, args: ["Sonnet 4.6"])
    let second = try openHub(in: registry, script: script, args: ["Opus 4.6"])
    let observer = try Support.awaitMain {
      try await registry.openNew(Support.makeOptions(kind: .codex))
    }
    let cached = try XCTUnwrap(second.modelChoice())
    XCTAssertEqual(registry.cachedModelChoice(for: .claude), cached)
    let database = try XCTUnwrap(store.database)
    try database.db.exec("PRAGMA query_only = ON;")
    defer { try? database.db.exec("PRAGMA query_only = OFF;") }
    var targets: [Set<ObjectIdentifier>] = []
    registry.onQuotaModelHintsChanged = { _, ids in targets.append(ids) }

    first.recordModelChoice(
      try XCTUnwrap(first.modelChoice()), from: .init(kind: .claude, customAdapterCommand: nil))

    XCTAssertEqual(targets, [[ObjectIdentifier(observer)]])
    XCTAssertEqual(registry.quotaModelHints().claudeDefaultDescription, "Sonnet 4.6")
    XCTAssertEqual(registry.cachedModelChoice(for: .claude), cached)
    XCTAssertEqual(store.modelChoice(for: .claude), cached)
  }

  func testHandoffFromClaudePublishesHintChangeWithCodexChoice() throws {
    let registry = HarnessHubRegistry()
    defer { Support.shutdownAll(registry) }
    let script = try makeHintACPAdapterScript()
    _ = try openHub(in: registry, script: script, args: ["Sonnet 4.6"])
    let hub = try openHub(in: registry, script: script, args: ["Opus 4.6"])
    XCTAssertEqual(registry.quotaModelHints().claudeDefaultDescription, "Opus 4.6")
    var targets: [Set<ObjectIdentifier>] = []
    registry.onQuotaModelHintsChanged = { _, ids in targets.append(ids) }

    let result = try Support.awaitMain {
      await hub.handoffRoot(to: .codex, model: .explicit("fake-large"), origin: .manual)
    }

    XCTAssertEqual(result, .switched(kind: .codex, model: "fake-large"))
    XCTAssertNotNil(hub.modelChoice())
    XCTAssertEqual(targets, [[ObjectIdentifier(hub)]])
    XCTAssertEqual(
      registry.quotaModelHints(preferredHub: hub).claudeDefaultDescription, "Sonnet 4.6")
  }

  func testRecoveryReleaseRestoresLiveClaudeChoiceAndCatalog() throws {
    let registry = HarnessHubRegistry()
    defer { Support.shutdownAll(registry) }
    let hub = try Support.awaitMain {
      try await registry.openNew(Support.makeOptions(kind: .codex, model: "fake-small"))
    }
    let world = HarnessFallbackWorld(chain: [Support.fake(.codex)])
    world.install(on: hub)
    let opus = claudeDefaultChoice("Opus 4.6")
    hub.recordModelChoice(
      opus, from: .init(kind: .claude, customAdapterCommand: nil), isRecoveryVerification: true)
    XCTAssertNil(hub.verifiedModelChoice(for: .claude))
    world.exhaust(.codex)
    hub.submitHuman("!say 待機")
    pumpMain(until: { HarnessAutoFallbackProbe.isWaitingRecovery(hub) }, "回復待ちへの移行")
    hub.recordModelChoice(
      opus, from: .init(kind: .claude, customAdapterCommand: nil), isRecoveryVerification: true)
    let other = try openHub(in: registry, script: makeHintACPAdapterScript(), args: ["Sonnet 4.6"])
    XCTAssertEqual(registry.quotaModelHints(preferredHub: hub).claudeDefaultDescription, "Opus 4.6")
    var targets: [Set<ObjectIdentifier>] = []
    registry.onQuotaModelHintsChanged = { _, ids in targets.append(ids) }

    world.recover(.codex)
    hub.handleFallbackPolicyChange(.usage(.codex))
    Support.waitForOutcomes(in: hub, atLeast: 1)

    XCTAssertNil(hub.rootSession.recoveryWait)
    XCTAssertEqual(targets, [[ObjectIdentifier(hub)]])
    XCTAssertEqual(
      registry.quotaModelHints(preferredHub: hub).claudeDefaultDescription, "Sonnet 4.6")
    let catalog = HarnessModelCatalog.resolveOptions(
      for: .claude, hubRegistry: registry, currentHub: hub)
    XCTAssertEqual(catalog.source, .live)
    XCTAssertEqual(catalog.options, HarnessModelCatalog.sanitizeOptions(from: other.modelChoice()))
    world.exhaust(.codex)
    hub.submitHuman("!say 再待機")
    pumpMain(until: { HarnessAutoFallbackProbe.isWaitingRecovery(hub) }, "再度の回復待ち")
    XCTAssertNil(hub.verifiedModelChoice(for: .claude))
  }

  func testBatchedModelOptionsUnionTargetsAndPreserveBroadcast() throws {
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    let registry = runtime.hubRegistry
    defer {
      Support.shutdownAll(registry)
      runtime.finalizeForTermination()
    }
    let hubs = try ["Sonnet", "Opus", "Haiku"].map { name in
      let hub = try makeTiedReadyHub(id: UUID().uuidString, updatedAt: Date(), desc: name)
      registry.entries[hub.conversationId] = .active(hub)
      HarnessFallbackWorld(chain: []).install(on: hub)
      return hub
    }
    let first: Set = [ObjectIdentifier(hubs[0])]
    let second: Set = [ObjectIdentifier(hubs[1])]
    let cases: [([Set<ObjectIdentifier>?], [Bool])] = [
      ([first, second], [false, false, true]), ([first, nil], [false, false, false]),
      ([nil, second], [false, false, false]), ([[]], [true, true, true]),
    ]
    for (targets, expected) in cases {
      for hub in hubs {
        hub.showRootExhaustedStopBanner(
          .init(candidates: [.init(kind: .claude, model: "default", reason: .poolReserved)]))
      }
      let revision = runtime.policySignals.revision
      var reasons: [HarnessFallbackPolicyChangeReason] = []
      runtime.onFallbackPolicyChanged = { reasons.append($0) }
      runtime.performBatchedFallbackPolicyChanges {
        for ids in targets {
          runtime.notifyFallbackPolicyChanged(.modelOptions(.claude), targetHubIds: ids)
        }
      }
      XCTAssertEqual(hubs.map { $0.rootExhaustedStopBanner != nil }, expected)
      XCTAssertEqual(reasons, [.modelOptions(.claude)])
      XCTAssertEqual(runtime.policySignals.revision, revision + 1)
    }
  }
}
