import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessUsageStoreTests {
  func testApplicablePoolsHandlesMultipleSameFamilyPoolsThirdPartyLabelAndUnknownModels() throws {
    let pro = pool("gemini-pro", used: 0.2)
    let flash = pool("gemini-flash", used: 1)
    let sharedGemini = pool("gemini", used: 1)
    let shared3p = HarnessQuotaPool(
      id: "group_1", label: "Third-Party Models",
      fiveHour: HarnessQuotaWindow(usedFraction: 1, resetsAt: nil, status: .exceeded),
      weekly: nil)
    let claudePool = pool("claude", used: 1)

    let split = HarnessCLIQuota(
      kind: .agy, state: .loaded, pools: [pro, flash], updatedAt: baseDate, isRefreshing: false)
    XCTAssertEqual(split.applicablePools(forModel: "gemini-pro", hints: .empty), [pro])
    XCTAssertEqual(split.applicablePools(forModel: "gemini-flash", hints: .empty), [flash])
    XCTAssertEqual(split.applicablePools(forModel: "gemini-ultra", hints: .empty), [pro, flash])
    XCTAssertEqual(split.applicablePools(forModel: nil, hints: .empty), [pro, flash])
    XCTAssertEqual(split.applicablePools(forModel: "default", hints: .empty), [pro, flash])
    XCTAssertTrue(split.applicablePools(forModel: "unknown-model", hints: .empty).isEmpty)

    let mixed = HarnessCLIQuota(
      kind: .agy, state: .loaded, pools: [pro, sharedGemini], updatedAt: baseDate,
      isRefreshing: false)
    XCTAssertEqual(
      mixed.applicablePools(forModel: "gemini-pro", hints: .empty), [pro, sharedGemini])
    XCTAssertEqual(mixed.applicablePools(forModel: "gemini-flash", hints: .empty), [sharedGemini])

    let thirdParty = HarnessCLIQuota(
      kind: .agy, state: .loaded, pools: [shared3p, claudePool], updatedAt: baseDate,
      isRefreshing: false)
    XCTAssertEqual(shared3p.agyFamily, "3p")
    XCTAssertEqual(
      thirdParty.applicablePools(forModel: "claude-sonnet-4", hints: .empty),
      [shared3p, claudePool])
    XCTAssertEqual(thirdParty.applicablePools(forModel: "gpt-5", hints: .empty), [shared3p])
    XCTAssertTrue(
      HarnessQuotaPool.matchesPool(
        kind: .agy, poolId: "third-party", model: "o3", hints: .empty))
    XCTAssertTrue(
      HarnessQuotaPool.matchesPool(
        kind: .agy, poolId: "openai", model: "anthropic/claude", hints: .empty))
    XCTAssertFalse(
      HarnessQuotaPool.matchesPool(
        kind: .agy, poolId: "gemini", model: "unknown-model", hints: .empty))
  }

  func testMultipleSameFamilyUndatedLimitsPopulateRetryLimitAndClearAllPools() throws {
    let unsupported = HarnessAdapterCommand(
      executable: "/bin/sh", arguments: ["-c", "--", "agy --mode acp \"$@\"", "_"],
      customAdapterCommand: "agy --mode acp",
      agyLaunch: .init(executable: nil, probePrefix: nil))
    let store = makeStore(StubHarnessUsageProvider())
    let raw =
      #"{"pools":["#
      + #"{"poolId":"gemini-pro","state":"exhausted","meters":["#
      + #"{"meterId":"primary","usedPercent":100,"window":"PT5H"}]},"#
      + #"{"poolId":"gemini","state":"exhausted","meters":["#
      + #"{"meterId":"primary","usedPercent":100,"window":"PT5H"}]}]}"#
    let status = try XCTUnwrap(
      HarnessACPDecode.quotaStatus(try XCTUnwrap(HarnessJSONValue.parse(line: Data(raw.utf8)))))
    store.handleSignal(
      .quotaStatusUpdated(kind: .agy, status: status, agyAdapterCommand: unsupported))

    let quota = try XCTUnwrap(store.agyQuota(for: unsupported))
    let eval = HarnessFallbackEvaluator.evaluate(
      kind: .agy, model: "gemini-pro", policy: HarnessFallbackFixtures.policy(quotas: [quota]))
    let limit = try XCTUnwrap(eval.retryLimit)
    XCTAssertEqual(Set(limit.pools.map(\.poolId)), ["gemini-pro", "gemini"])

    store.handleSignal(
      .agyRetrySucceeded(
        .init(adapter: unsupported, model: "gemini-pro", limit: limit),
        completedModel: "gemini-pro"))
    let after = try XCTUnwrap(store.agyQuota(for: unsupported))
    XCTAssertTrue(after.pools.isEmpty)
  }

  func testClearingOnePeriodOfSingleGenericPoolPreservesRemainingPeriodApplicability() throws {
    let unsupported = HarnessAdapterCommand(
      executable: "/bin/sh", arguments: ["-c", "--", "agy --mode acp \"$@\"", "_"],
      customAdapterCommand: "agy --mode acp",
      agyLaunch: .init(executable: nil, probePrefix: nil))
    let store = makeStore(StubHarnessUsageProvider())
    let raw =
      #"{"pools":[{"poolId":"default","state":"exhausted","meters":["#
      + #"{"meterId":"primary","usedPercent":100,"window":"PT5H"},"#
      + #"{"meterId":"secondary","usedPercent":95,"window":"P7D"}]}]}"#
    let status = try XCTUnwrap(
      HarnessACPDecode.quotaStatus(try XCTUnwrap(HarnessJSONValue.parse(line: Data(raw.utf8)))))
    store.handleSignal(
      .quotaStatusUpdated(kind: .agy, status: status, agyAdapterCommand: unsupported))

    let before = try XCTUnwrap(store.agyQuota(for: unsupported))
    let serial = try XCTUnwrap(before.pools.first?.fiveHour?.manualRetrySerial)
    let retry = HarnessAgyManualRetry(
      adapter: unsupported, model: nil,
      limit: .init(poolId: "default", family: nil, serials: [.fiveHour: serial]))
    XCTAssertTrue(retry.matches("gemini-pro"))
    XCTAssertTrue(retry.matches("claude-sonnet-4"))

    store.handleSignal(.agyRetrySucceeded(retry, completedModel: "gemini-pro"))
    let after = try XCTUnwrap(store.agyQuota(for: unsupported))
    XCTAssertFalse(after.isPartial)
    XCTAssertEqual(after.applicablePools(forModel: "gemini-pro", hints: .empty).count, 1)
    XCTAssertEqual(after.applicablePools(forModel: "unknown-model", hints: .empty).count, 1)
    XCTAssertEqual(after.pools.first?.weekly?.usedPercent, 95)
  }

  func testManualRetryMatchesLabelDerivedFamilyAndRuntimeRecordOutcomeClassifiesModelMatch() throws
  {
    let labelPool = HarnessQuotaPool(
      id: "tier_1", label: "Gemini Models",
      fiveHour: HarnessQuotaWindow(
        usedFraction: 1, resetsAt: nil, status: .exceeded, manualRetrySerial: 7),
      weekly: nil)
    let limit = try XCTUnwrap(
      HarnessAgyManualRetry.Limit(pools: [
        try XCTUnwrap(HarnessAgyManualRetry.PoolLimit(pool: labelPool))
      ]))
    XCTAssertEqual(limit.family, "gemini")
    let retry = HarnessAgyManualRetry(adapter: Self.agyAdapter, model: nil, limit: limit)
    XCTAssertTrue(retry.matches("gemini-pro"))
    XCTAssertFalse(retry.matches("claude-sonnet-4"))

    let store = makeStore(StubHarnessUsageProvider())
    XCTAssertEqual(
      store.applyRuntimeQuotaExceeded(
        kind: .agy, model: "gemini-pro", hints: .empty,
        detail: exceeded(poolId: "gemini", meterId: "primary"),
        agyAdapterCommand: Self.agyAdapter),
      .recordedForModel)
    XCTAssertEqual(
      store.applyRuntimeQuotaExceeded(
        kind: .agy, model: "gemini-pro", hints: .empty,
        detail: exceeded(poolId: "3p", meterId: "primary"),
        agyAdapterCommand: Self.agyAdapter),
      .recordedOtherPool)
    XCTAssertEqual(
      store.applyRuntimeQuotaExceeded(
        kind: .agy, model: "unknown-model", hints: .empty,
        detail: exceeded(poolId: nil, meterId: "primary"),
        agyAdapterCommand: Self.agyAdapter),
      .notRecorded)
  }

  func testSettleShellPATHMigratesRefreshKeyAndPolicyChangeTargetToResolvedAdapter() throws {
    let settledAdapter = HarnessAdapterCommand(
      executable: "/settled/agy", arguments: ["acp"],
      agyLaunch: .init(executable: nil, probePrefix: []))
    let provider = StubHarnessUsageProvider()
    let store = HarnessUsageStore(provider: provider)
    store.monotonicNow = { [unowned self] in uptime }
    store.now = { [unowned self] in wallClock }
    let resolved = LockedBox<HarnessAdapterCommand?>(nil)
    store.agyAdapterCommandProvider = { _ in resolved.get() }
    let settleGate = DispatchSemaphore(value: 0)
    let enteredSettle = LockedBox(false)
    let probeGate = AsyncGate()
    defer {
      settleGate.signal()
      probeGate.release()
    }
    store.settleShellPATH = {
      enteredSettle.set(true)
      _ = settleGate.wait(timeout: .now() + 10)
      resolved.set(settledAdapter)
    }
    provider.agyAdapters.set([nil: settledAdapter])
    provider.gates.set([probeGate])
    let limit = pool("gemini", used: 0.4)
    provider.outcomes.set([.agy: .loaded(pools: [limit], overage: nil)])

    var notifiedTargets: [(HarnessUsageStore.AgyTarget, Bool)] = []
    store.onPolicyChange = { key, isManual in notifiedTargets.append((key.target, isManual)) }

    let refresh = store.refresh(kinds: [.agy], isManual: true)
    pumpMain(until: { enteredSettle.get() })
    settleGate.signal()
    pumpMain(until: { probeGate.hasEntered })
    XCTAssertTrue(store.isRefreshing(agyTarget: .resolved(settledAdapter.target)))
    XCTAssertFalse(store.isRefreshing(agyTarget: .unresolved(nil)))
    let joined = store.refresh(kinds: [.agy], force: true)
    probeGate.release()
    finish(refresh)
    finish(joined)

    XCTAssertEqual(provider.callCount, 1)
    XCTAssertEqual(store.agyQuota(for: settledAdapter)?.pools, [limit])
    XCTAssertEqual(notifiedTargets.count, 1)
    XCTAssertEqual(notifiedTargets.first?.0, .resolved(settledAdapter.target))
    XCTAssertEqual(notifiedTargets.first?.1, true)
    XCTAssertNil(store.refreshIfStale(kinds: [.agy]))
  }

  func testSettleShellPATHJoinsAlreadyRunningRefreshOnResolvedTarget() throws {
    let settledAdapter = HarnessAdapterCommand(
      executable: "/settled/agy", arguments: ["acp"],
      agyLaunch: .init(executable: nil, probePrefix: []))
    let provider = StubHarnessUsageProvider()
    let store = HarnessUsageStore(provider: provider)
    store.monotonicNow = { [unowned self] in uptime }
    store.now = { [unowned self] in wallClock }
    let resolved = LockedBox<HarnessAdapterCommand?>(nil)
    store.agyAdapterCommandProvider = { _ in resolved.get() }
    let settleGate = DispatchSemaphore(value: 0)
    let enteredSettle = LockedBox(false)
    let probeGate = AsyncGate()
    defer {
      settleGate.signal()
      probeGate.release()
    }
    store.settleShellPATH = {
      enteredSettle.set(true)
      _ = settleGate.wait(timeout: .now() + 10)
      resolved.set(settledAdapter)
    }
    provider.agyAdapters.set([nil: settledAdapter])
    provider.gates.set([probeGate])
    let limit = pool("gemini", used: 0.25)
    provider.outcomes.set([.agy: .loaded(pools: [limit], overage: nil)])

    var manualNotifications = 0
    store.onPolicyChange = { key, isManual in
      if key.target == .resolved(settledAdapter.target), isManual { manualNotifications += 1 }
    }

    let first = store.refresh(kinds: [.agy], isManual: true)
    pumpMain(until: { enteredSettle.get() })
    let connected = store.refresh(kinds: [.agy], connectedAgy: settledAdapter)
    pumpMain(until: { probeGate.hasEntered })
    settleGate.signal()
    pumpMain(until: { store.currentRefresh.count == 1 })
    probeGate.release()
    finish(first)
    finish(connected)

    XCTAssertEqual(provider.callCount, 1)
    XCTAssertEqual(store.agyQuota(for: settledAdapter)?.pools, [limit])
    XCTAssertEqual(manualNotifications, 1)
  }

  func testRepeatedUnsupportedAgyACPStatusPreservesExistingManualRetrySerial() throws {
    let unsupported = HarnessAdapterCommand(
      executable: "/bin/sh", arguments: ["-c", "--", "agy --mode acp \"$@\"", "_"],
      customAdapterCommand: "agy --mode acp",
      agyLaunch: .init(executable: nil, probePrefix: nil))
    let store = makeStore(StubHarnessUsageProvider())
    let raw =
      #"{"pools":[{"poolId":"gemini","state":"exhausted","meters":["#
      + #"{"meterId":"primary","usedPercent":100,"window":"PT5H"}]}]}"#
    let status = try XCTUnwrap(
      HarnessACPDecode.quotaStatus(try XCTUnwrap(HarnessJSONValue.parse(line: Data(raw.utf8)))))
    store.handleSignal(
      .quotaStatusUpdated(kind: .agy, status: status, agyAdapterCommand: unsupported))
    let initialSerial = try XCTUnwrap(
      store.agyQuota(for: unsupported)?.pools.first?.fiveHour?.manualRetrySerial)

    store.handleSignal(
      .quotaStatusUpdated(kind: .agy, status: status, agyAdapterCommand: unsupported))
    let afterStatus = try XCTUnwrap(
      store.agyQuota(for: unsupported)?.pools.first?.fiveHour?.manualRetrySerial)
    XCTAssertEqual(afterStatus, initialSerial)

    store.handleSignal(
      .quotaExceeded(
        kind: .agy, model: "gemini-pro", sessionModelHints: nil,
        detail: exceeded(poolId: "gemini", meterId: "primary"), agyAdapterCommand: unsupported))
    let afterRuntime = try XCTUnwrap(
      store.agyQuota(for: unsupported)?.pools.first?.fiveHour?.manualRetrySerial)
    XCTAssertGreaterThan(afterRuntime, initialSerial)
  }

  func testUnsupportedAgyAssignsSerialToUndatedThresholdWindowAndClearsOnlyReachedWindows() throws {
    let unsupported = HarnessAdapterCommand(
      executable: "/bin/sh", arguments: ["-c", "--", "agy --mode acp \"$@\"", "_"],
      customAdapterCommand: "agy --mode acp",
      agyLaunch: .init(executable: nil, probePrefix: nil))
    let store = makeStore(StubHarnessUsageProvider())
    let raw =
      #"{"pools":[{"poolId":"gemini","state":"available","meters":["#
      + #"{"meterId":"primary","usedPercent":100,"window":"PT5H"},"#
      + #"{"meterId":"secondary","usedPercent":88,"window":"P7D"}]}]}"#
    let status = try XCTUnwrap(
      HarnessACPDecode.quotaStatus(try XCTUnwrap(HarnessJSONValue.parse(line: Data(raw.utf8)))))
    store.handleSignal(
      .quotaStatusUpdated(kind: .agy, status: status, agyAdapterCommand: unsupported))
    let quota = try XCTUnwrap(store.agyQuota(for: unsupported))
    let gemini = try XCTUnwrap(quota.pools.first)
    XCTAssertNotNil(gemini.fiveHour?.manualRetrySerial)
    XCTAssertNotNil(gemini.weekly?.manualRetrySerial)

    let limitOnlyEval = HarnessFallbackEvaluator.evaluate(
      kind: .agy, model: "gemini-pro",
      policy: HarnessFallbackFixtures.policy(threshold: .limitOnly, quotas: [quota]))
    let limitOnly = try XCTUnwrap(limitOnlyEval.retryLimit)
    XCTAssertEqual(limitOnly.pools.first?.serials.keys.map(\.self), [.fiveHour])
    store.handleSignal(
      .agyRetrySucceeded(
        .init(adapter: unsupported, model: "gemini-pro", limit: limitOnly),
        completedModel: "gemini-pro"))
    let after = try XCTUnwrap(store.agyQuota(for: unsupported)?.pools.first)
    XCTAssertNil(after.fiveHour)
    XCTAssertEqual(after.weekly?.usedPercent, 88)
    XCTAssertNotNil(after.weekly?.manualRetrySerial)
  }

  func testUnprobeableAgyRefreshPropagatesWorkingDirectoryToKeyDisplayAndPolicyChange() throws {
    let base = HarnessAdapterCommand(
      executable: "/bin/sh", arguments: ["-c", "--", "./bin/agy acp \"$@\"", "_"],
      customAdapterCommand: "./bin/agy acp",
      agyLaunch: .init(executable: nil, probePrefix: nil))
    let provider = StubHarnessUsageProvider()
    provider.agyAdapters.set(["./bin/agy acp": base])
    provider.outcomes.set([.agy: .notQueried])
    let gate = AsyncGate()
    defer { gate.release() }
    provider.gates.set([gate])
    let store = HarnessUsageStore(provider: provider)
    store.monotonicNow = { [unowned self] in uptime }
    store.now = { [unowned self] in wallClock }
    store.agyAdapterCommandProvider = { _ in base }
    var notifiedTargets: [HarnessUsageStore.AgyTarget] = []
    store.onPolicyChange = { key, isManual in
      if isManual { notifiedTargets.append(key.target) }
    }

    let dirA = "/tmp/orbe-dir-a"
    let dirB = "/tmp/orbe-dir-b"
    let targetA = HarnessUsageStore.AgyTarget(
      command: "./bin/agy acp", adapter: base.inDirectory(dirA))
    let targetB = HarnessUsageStore.AgyTarget(
      command: "./bin/agy acp", adapter: base.inDirectory(dirB))

    let task = store.refresh(
      kinds: [.agy], force: true, isManual: true,
      customAdapterCommands: [.agy: "./bin/agy acp"], cwd: dirA)
    pumpMain(until: { gate.hasEntered })
    XCTAssertTrue(store.isRefreshing(agyTarget: targetA))
    XCTAssertFalse(store.canRefreshManually(agyTarget: targetA))
    XCTAssertFalse(store.isRefreshing(agyTarget: targetB))
    XCTAssertTrue(store.canRefreshManually(agyTarget: targetB))
    XCTAssertEqual(
      store.displayedAgyQuota(command: "./bin/agy acp", adapter: base.inDirectory(dirA))?
        .isRefreshing,
      true)
    XCTAssertNil(store.displayedAgyQuota(command: "./bin/agy acp", adapter: base.inDirectory(dirB)))

    gate.release()
    finish(task)
    XCTAssertEqual(notifiedTargets, [targetA])
  }
}
