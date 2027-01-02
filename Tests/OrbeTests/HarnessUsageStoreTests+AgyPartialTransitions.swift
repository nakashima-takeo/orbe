import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessUsageStoreTests {
  private var transitionUnsupportedAgyAdapter: HarnessAdapterCommand {
    HarnessAdapterCommand(
      executable: "/bin/sh", arguments: ["-c", "--", "agy --mode acp \"$@\"", "_"],
      customAdapterCommand: "agy --mode acp",
      agyLaunch: .init(executable: nil, probePrefix: nil))
  }

  private func decodeTransitionStatus(_ raw: String) throws -> HarnessACPQuotaStatus {
    try XCTUnwrap(
      HarnessACPDecode.quotaStatus(try XCTUnwrap(HarnessJSONValue.parse(line: Data(raw.utf8)))))
  }

  func testOmittedBucketIdDedicatedPoolsAvoidDuplicatesCarryOtherMetersAndRejectMismatchedSingle()
    throws
  {
    try assertMultiPoolLimitReplacesInferredAndInheritsResetWithoutPartial()
    try assertMultiPoolStatusCarriesOtherMeterAndFormalSharedSupersedesDedicated()
    try assertSingleDifferentDedicatedPoolIsNotFalselyMatched()
  }

  private func assertMultiPoolLimitReplacesInferredAndInheritsResetWithoutPartial() throws {
    let provider = StubHarnessUsageProvider()
    let store = makeStore(provider)
    wallClock = baseDate
    let reset = baseDate + 600
    let proPool = HarnessQuotaPool(
      id: "gemini pro", label: "Gemini Pro",
      fiveHour: HarnessQuotaWindow(usedFraction: 0.2, resetsAt: reset, status: nil),
      weekly: HarnessQuotaWindow(usedFraction: 1.0, resetsAt: nil, status: .exceeded),
      isInferredID: true)
    let flashPool = HarnessQuotaPool(
      id: "gemini flash", label: "Gemini Flash",
      fiveHour: HarnessQuotaWindow(usedFraction: 0.1, resetsAt: nil, status: nil),
      weekly: nil, isInferredID: true)
    let claudePool = HarnessQuotaPool(
      id: "claude", label: "Claude",
      fiveHour: HarnessQuotaWindow(usedFraction: 0.3, resetsAt: nil, status: nil),
      weekly: nil, isInferredID: true)
    provider.outcomes.set([.agy: .loaded(pools: [proPool, flashPool, claudePool], overage: nil)])
    finish(store.refresh(kinds: [.agy], force: true))

    XCTAssertEqual(
      store.applyRuntimeQuotaExceeded(
        kind: .agy, model: "gemini-pro", hints: .empty,
        detail: exceeded(poolId: "gemini-pro", meterId: "primary"),
        agyAdapterCommand: Self.agyAdapter),
      .recordedForModel)
    let after = try XCTUnwrap(store.agyQuota(for: Self.agyAdapter))
    XCTAssertFalse(after.isPartial)
    XCTAssertEqual(Set(after.pools.map(\.id)), ["gemini-pro", "gemini flash", "claude"])
    let mergedPro = try XCTUnwrap(after.pools.first { $0.id == "gemini-pro" })
    XCTAssertEqual(mergedPro.fiveHour?.resetsAt, reset)
    XCTAssertTrue(mergedPro.weekly?.isExhausted == true)
    XCTAssertFalse(after.exhaustionSummary(forModel: "gemini-flash", hints: .empty).isExhausted)
  }

  private func assertMultiPoolStatusCarriesOtherMeterAndFormalSharedSupersedesDedicated() throws {
    let provider = StubHarnessUsageProvider()
    let store = makeStore(provider)
    let proPool = HarnessQuotaPool(
      id: "gemini pro", label: "Gemini Pro",
      fiveHour: HarnessQuotaWindow(usedFraction: 1.0, resetsAt: nil, status: .exceeded),
      weekly: HarnessQuotaWindow(usedFraction: 1.0, resetsAt: nil, status: .exceeded),
      isInferredID: true)
    let flashPool = HarnessQuotaPool(
      id: "gemini flash", label: "Gemini Flash",
      fiveHour: HarnessQuotaWindow(usedFraction: 0.2, resetsAt: nil, status: nil),
      weekly: nil, isInferredID: true)
    let thirdPartyPool = HarnessQuotaPool(
      id: "3p", label: "Third-Party",
      fiveHour: HarnessQuotaWindow(usedFraction: 0.1, resetsAt: nil, status: nil),
      weekly: nil, isInferredID: true)
    provider.outcomes.set([
      .agy: .loaded(pools: [proPool, flashPool, thirdPartyPool], overage: nil)
    ])
    finish(store.refresh(kinds: [.agy], force: true))

    let proPrimaryAvailable =
      #"{"pools":[{"poolId":"gemini-pro","state":"available","meters":["#
      + #"{"meterId":"primary","usedPercent":25,"window":"PT5H"}]}]}"#
    store.handleSignal(
      .quotaStatusUpdated(
        kind: .agy, status: try decodeTransitionStatus(proPrimaryAvailable),
        agyAdapterCommand: Self.agyAdapter))
    let afterPro = try XCTUnwrap(store.agyQuota(for: Self.agyAdapter))
    XCTAssertFalse(afterPro.isPartial)
    XCTAssertEqual(Set(afterPro.pools.map(\.id)), ["gemini-pro", "gemini flash", "3p"])
    let proAfter = try XCTUnwrap(afterPro.pools.first { $0.id == "gemini-pro" })
    XCTAssertEqual(proAfter.fiveHour?.usedPercent, 25)
    XCTAssertTrue(proAfter.weekly?.isExhausted == true)

    let formalSharedStore = makeStore(provider)
    finish(formalSharedStore.refresh(kinds: [.agy], force: true))
    let sharedGeminiRaw =
      #"{"pools":[{"poolId":"gemini","state":"available","meters":["#
      + #"{"meterId":"primary","usedPercent":30,"window":"PT5H"}]}]}"#
    formalSharedStore.handleSignal(
      .quotaStatusUpdated(
        kind: .agy, status: try decodeTransitionStatus(sharedGeminiRaw),
        agyAdapterCommand: Self.agyAdapter))
    let afterShared = try XCTUnwrap(formalSharedStore.agyQuota(for: Self.agyAdapter))
    XCTAssertFalse(afterShared.isPartial)
    XCTAssertEqual(Set(afterShared.pools.map(\.id)), ["gemini", "3p"])
  }

  private func assertSingleDifferentDedicatedPoolIsNotFalselyMatched() throws {
    let provider = StubHarnessUsageProvider()
    let store = makeStore(provider)
    let flashOnly = HarnessQuotaPool(
      id: "gemini flash", label: "Gemini Flash",
      fiveHour: HarnessQuotaWindow(usedFraction: 0.2, resetsAt: nil, status: nil),
      weekly: nil, isInferredID: true)
    provider.outcomes.set([.agy: .loaded(pools: [flashOnly], overage: nil)])
    finish(store.refresh(kinds: [.agy], force: true))

    XCTAssertEqual(
      store.applyRuntimeQuotaExceeded(
        kind: .agy, model: "gemini-pro", hints: .empty,
        detail: exceeded(poolId: "gemini-pro", meterId: "primary"),
        agyAdapterCommand: Self.agyAdapter),
      .recordedForModel)
    let afterLimit = try XCTUnwrap(store.agyQuota(for: Self.agyAdapter))
    XCTAssertTrue(afterLimit.isPartial)
    XCTAssertEqual(Set(afterLimit.pools.map(\.id)), ["gemini flash", "gemini-pro"])
    XCTAssertFalse(
      afterLimit.exhaustionSummary(forModel: "gemini-flash", hints: .empty).isExhausted)
    XCTAssertTrue(afterLimit.exhaustionSummary(forModel: "gemini-pro", hints: .empty).isExhausted)
  }

  func testLoadedAgyPromotesAndPreservesIsPartialAcrossQueryCarryoverNarrowingAndDirectExceeded()
    throws
  {
    try assertQueryMissingPoolsWithKnownPoolInterruptPromotesIsPartial()
    try assertSharedInferredNarrowedToDedicatedPromotesAndPreventsDemotion()
    try assertDirectApplyingRuntimeExceededSetsIsPartialForNewAndNarrowedPools()
  }

  private func assertQueryMissingPoolsWithKnownPoolInterruptPromotesIsPartial() throws {
    let provider = StubHarnessUsageProvider()
    let store = makeStore(provider)
    let fullPools = [
      pool("3p", used: 0.15), pool("gemini-pro", used: 0.2), pool("gemini-flash", used: 0.1),
    ]
    provider.outcomes.set([.agy: .loaded(pools: fullPools, overage: nil)])
    finish(store.refresh(kinds: [.agy], force: true))
    XCTAssertEqual(store.agyQuota(for: Self.agyAdapter)?.isPartial, false)

    let gate = AsyncGate()
    defer { gate.release() }
    provider.gates.set([gate])
    provider.outcomes.set([.agy: .loaded(pools: [pool("3p", used: 0.15)], overage: nil)])
    let inFlight = store.refresh(kinds: [.agy], force: true)
    pumpMain(until: { gate.hasEntered })

    store.handleSignal(
      .quotaExceeded(
        kind: .agy, model: "gemini-pro", sessionModelHints: nil,
        detail: exceeded(poolId: "gemini-pro", meterId: "primary"),
        agyAdapterCommand: Self.agyAdapter))
    gate.release()
    finish(inFlight)

    let after = try XCTUnwrap(store.agyQuota(for: Self.agyAdapter))
    XCTAssertTrue(after.isPartial)
    XCTAssertEqual(Set(after.pools.map(\.id)), ["3p", "gemini-pro"])
    XCTAssertTrue(after.applicablePools(forModel: "gemini-flash", hints: .empty).isEmpty)
    XCTAssertFalse(after.exhaustionSummary(forModel: "gemini-flash", hints: .empty).isExhausted)
  }

  private func assertSharedInferredNarrowedToDedicatedPromotesAndPreventsDemotion() throws {
    let unsupportedStore = makeStore(StubHarnessUsageProvider())
    XCTAssertEqual(
      unsupportedStore.applyRuntimeQuotaExceeded(
        kind: .agy, model: "gemini-pro", hints: .empty,
        detail: exceeded(poolId: nil, meterId: "primary"),
        agyAdapterCommand: transitionUnsupportedAgyAdapter),
      .recordedForModel)
    XCTAssertEqual(unsupportedStore.agyQuota(for: transitionUnsupportedAgyAdapter)?.isPartial, true)

    let singleProStatus =
      #"{"pools":[{"poolId":"gemini-pro","state":"exhausted","meters":["#
      + #"{"meterId":"primary","usedPercent":100,"window":"PT5H"}]}]}"#
    unsupportedStore.handleSignal(
      .quotaStatusUpdated(
        kind: .agy, status: try decodeTransitionStatus(singleProStatus),
        agyAdapterCommand: transitionUnsupportedAgyAdapter))
    let afterDemotionCheck = try XCTUnwrap(
      unsupportedStore.agyQuota(for: transitionUnsupportedAgyAdapter))
    XCTAssertTrue(afterDemotionCheck.isPartial)
    XCTAssertEqual(afterDemotionCheck.pools.map(\.id), ["gemini-pro"])
    XCTAssertTrue(
      afterDemotionCheck.applicablePools(forModel: "gemini-flash", hints: .empty).isEmpty)

    let provider = StubHarnessUsageProvider()
    let json = """
      {"status":"SUCCESS","command":{"name":"usage","data":{"groups":[
        {"name":"Gemini Models","buckets":[{"window":"5h","remaining_fraction":0.8}]},
        {"name":"Third-Party Models","buckets":[{"window":"5h","remaining_fraction":0.9}]}
      ]}}}
      """
    guard case .pools(let parsed) = HarnessAgyUsageParse.parse(Data(json.utf8)) else {
      return XCTFail("グループ解析に失敗")
    }
    provider.outcomes.set([.agy: .loaded(pools: parsed, overage: nil)])

    let statusStore = makeStore(provider)
    finish(statusStore.refresh(kinds: [.agy], force: true))
    XCTAssertEqual(statusStore.agyQuota(for: Self.agyAdapter)?.isPartial, false)
    statusStore.handleSignal(
      .quotaStatusUpdated(
        kind: .agy, status: try decodeTransitionStatus(singleProStatus),
        agyAdapterCommand: Self.agyAdapter))
    let afterStatusNarrow = try XCTUnwrap(statusStore.agyQuota(for: Self.agyAdapter))
    XCTAssertTrue(afterStatusNarrow.isPartial)
    XCTAssertTrue(
      afterStatusNarrow.applicablePools(forModel: "gemini-flash", hints: .empty).isEmpty)

    let limitStore = makeStore(provider)
    finish(limitStore.refresh(kinds: [.agy], force: true))
    XCTAssertEqual(limitStore.agyQuota(for: Self.agyAdapter)?.isPartial, false)
    XCTAssertEqual(
      limitStore.applyRuntimeQuotaExceeded(
        kind: .agy, model: "gemini-pro", hints: .empty,
        detail: exceeded(poolId: "gemini-pro", meterId: "primary"),
        agyAdapterCommand: Self.agyAdapter),
      .recordedForModel)
    let afterLimitNarrow = try XCTUnwrap(limitStore.agyQuota(for: Self.agyAdapter))
    XCTAssertTrue(afterLimitNarrow.isPartial)
    XCTAssertTrue(
      afterLimitNarrow.applicablePools(forModel: "gemini-flash", hints: .empty).isEmpty)
  }

  private func assertDirectApplyingRuntimeExceededSetsIsPartialForNewAndNarrowedPools() throws {
    let loadedThirdParty = HarnessCLIQuota(
      kind: .agy, state: .loaded, pools: [pool("3p", used: 0.1)], updatedAt: baseDate,
      isRefreshing: false, isPartial: false)
    let added = try XCTUnwrap(
      loadedThirdParty.applyingRuntimeExceeded(
        exceeded(poolId: "gemini-pro", meterId: "primary"), model: "gemini-pro", hints: .empty,
        at: baseDate))
    XCTAssertTrue(added.isPartial)
    XCTAssertTrue(added.applicablePools(forModel: "gemini-flash", hints: .empty).isEmpty)

    let loadedFull = HarnessCLIQuota(
      kind: .agy, state: .loaded,
      pools: [pool("3p", used: 0.1), pool("gemini-pro", used: 0.2)], updatedAt: baseDate,
      isRefreshing: false, isPartial: false)
    let updatedExisting = try XCTUnwrap(
      loadedFull.applyingRuntimeExceeded(
        exceeded(poolId: "gemini-pro", meterId: "primary"), model: "gemini-pro", hints: .empty,
        at: baseDate))
    XCTAssertFalse(updatedExisting.isPartial)

    let sharedInferred = HarnessQuotaPool(
      id: "gemini models", label: "Gemini Models",
      fiveHour: HarnessQuotaWindow(usedFraction: 0.2, resetsAt: nil, status: nil),
      weekly: nil, isInferredID: true)
    let loadedSharedInferred = HarnessCLIQuota(
      kind: .agy, state: .loaded, pools: [sharedInferred], updatedAt: baseDate,
      isRefreshing: false, isPartial: false)
    let narrowed = try XCTUnwrap(
      loadedSharedInferred.applyingRuntimeExceeded(
        exceeded(poolId: "gemini-pro", meterId: "primary"), model: "gemini-pro", hints: .empty,
        at: baseDate))
    XCTAssertTrue(narrowed.isPartial)
    XCTAssertTrue(narrowed.applicablePools(forModel: "gemini-flash", hints: .empty).isEmpty)
  }
}
