import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessUsageStoreTests {
  private var unsupportedAgyAdapter: HarnessAdapterCommand {
    HarnessAdapterCommand(
      executable: "/bin/sh", arguments: ["-c", "--", "agy --mode acp \"$@\"", "_"],
      customAdapterCommand: "agy --mode acp",
      agyLaunch: .init(executable: nil, probePrefix: nil))
  }

  private func decodeStatus(_ raw: String) throws -> HarnessACPQuotaStatus {
    try XCTUnwrap(
      HarnessACPDecode.quotaStatus(try XCTUnwrap(HarnessJSONValue.parse(line: Data(raw.utf8)))))
  }

  func testApplicableAgyPoolsPreventsCrossModelLeakOnExpiryPartialClearAndPartialRecord() throws {
    let activePro = pool("gemini-pro", used: 1)
    let expiredFlash = pool("gemini-flash", used: 1, resetsAt: baseDate)
    let split = HarnessCLIQuota(
      kind: .agy, state: .loaded, pools: [activePro, expiredFlash], updatedAt: baseDate,
      isRefreshing: false)
    XCTAssertTrue(
      split.applicablePools(forModel: "gemini-flash", hints: .empty, at: baseDate).isEmpty)
    XCTAssertEqual(
      split.applicablePools(forModel: "gemini-pro", hints: .empty, at: baseDate), [activePro])

    let expiredShared3p = HarnessQuotaPool(
      id: "group_1", label: "Third-Party Models",
      fiveHour: HarnessQuotaWindow(usedFraction: 1, resetsAt: baseDate, status: .exceeded),
      weekly: nil)
    let activeClaude = pool("claude", used: 1)
    let mixed3p = HarnessCLIQuota(
      kind: .agy, state: .loaded, pools: [expiredShared3p, activeClaude], updatedAt: baseDate,
      isRefreshing: false)
    XCTAssertTrue(mixed3p.applicablePools(forModel: "gpt-5", hints: .empty, at: baseDate).isEmpty)
    XCTAssertEqual(
      mixed3p.applicablePools(forModel: "claude-sonnet-4", hints: .empty, at: baseDate),
      [activeClaude])

    let store = makeStore(StubHarnessUsageProvider())
    XCTAssertEqual(
      store.applyRuntimeQuotaExceeded(
        kind: .agy, model: "gemini-flash", hints: .empty,
        detail: exceeded(poolId: "gemini-pro", meterId: "primary"),
        agyAdapterCommand: unsupportedAgyAdapter),
      .recordedOtherPool)
    let partialRecorded = try XCTUnwrap(store.agyQuota(for: unsupportedAgyAdapter))
    XCTAssertTrue(partialRecorded.isPartial)
    XCTAssertTrue(partialRecorded.applicablePools(forModel: "gemini-flash", hints: .empty).isEmpty)
    XCTAssertEqual(
      partialRecorded.applicablePools(forModel: "gemini-pro", hints: .empty).map(\.id),
      ["gemini-pro"])

    let clearStore = makeStore(StubHarnessUsageProvider())
    let raw =
      #"{"pools":["#
      + #"{"poolId":"gemini-pro","state":"exhausted","meters":["#
      + #"{"meterId":"primary","usedPercent":100,"window":"PT5H"}]},"#
      + #"{"poolId":"gemini-flash","state":"exhausted","meters":["#
      + #"{"meterId":"primary","usedPercent":100,"window":"PT5H"}]}]}"#
    clearStore.handleSignal(
      .quotaStatusUpdated(
        kind: .agy, status: try decodeStatus(raw), agyAdapterCommand: unsupportedAgyAdapter))
    let beforeClear = try XCTUnwrap(clearStore.agyQuota(for: unsupportedAgyAdapter))
    let eval = HarnessFallbackEvaluator.evaluate(
      kind: .agy, model: nil, policy: HarnessFallbackFixtures.policy(quotas: [beforeClear]))
    let limit = try XCTUnwrap(eval.retryLimit)
    clearStore.handleSignal(
      .agyRetrySucceeded(
        .init(adapter: unsupportedAgyAdapter, model: nil, limit: limit),
        completedModel: "gemini-flash"))
    let afterClear = try XCTUnwrap(clearStore.agyQuota(for: unsupportedAgyAdapter))
    XCTAssertTrue(afterClear.isPartial)
    XCTAssertEqual(afterClear.pools.map(\.id), ["gemini-pro"])
    XCTAssertTrue(afterClear.applicablePools(forModel: "gemini-flash", hints: .empty).isEmpty)
    XCTAssertEqual(
      afterClear.applicablePools(forModel: "gemini-pro", hints: .empty).map(\.id),
      ["gemini-pro"])
  }

  func testOmittedBucketIdGroupsSeparateGeminiProFlashAndKeepMultiVendorThirdPartyShared() throws {
    let json = """
      {"status":"SUCCESS","command":{"name":"usage","data":{"groups":[
        {"name":"Gemini Pro","buckets":[{"window":"5h","remaining_fraction":0.0}]},
        {"name":"Gemini Flash","buckets":[{"window":"5h","remaining_fraction":0.9}]},
        {"name":"Claude and GPT models","buckets":[{"window":"5h","remaining_fraction":0.5}]}
      ]}}}
      """
    guard case .pools(let pools) = HarnessAgyUsageParse.parse(Data(json.utf8)) else {
      return XCTFail("グループ解析に失敗")
    }
    XCTAssertTrue(pools.allSatisfy(\.isInferredID))
    let quota = HarnessCLIQuota(
      kind: .agy, state: .loaded, pools: pools, updatedAt: baseDate, isRefreshing: false)
    XCTAssertEqual(
      quota.applicablePools(forModel: "gemini-2.5-pro", hints: .empty).map(\.id), ["gemini pro"])
    XCTAssertEqual(
      quota.applicablePools(forModel: "gemini-2.5-flash", hints: .empty).map(\.id),
      ["gemini flash"])
    XCTAssertFalse(
      quota.exhaustionSummary(forModel: "gemini-2.5-flash", hints: .empty).isExhausted)
    XCTAssertTrue(
      quota.exhaustionSummary(forModel: "gemini-2.5-pro", hints: .empty).isExhausted)
    XCTAssertEqual(
      quota.applicablePools(forModel: "claude-sonnet-4", hints: .empty).map(\.id),
      ["claude and gpt models"])
    XCTAssertEqual(
      quota.applicablePools(forModel: "gpt-5", hints: .empty).map(\.id),
      ["claude and gpt models"])

    let split3pJSON = """
      {"status":"SUCCESS","command":{"name":"usage","data":{"groups":[
        {"name":"Claude","buckets":[{"window":"5h","remaining_fraction":0.0}]},
        {"name":"GPT","buckets":[{"window":"5h","remaining_fraction":0.8}]}
      ]}}}
      """
    guard case .pools(let split3pPools) = HarnessAgyUsageParse.parse(Data(split3pJSON.utf8)) else {
      return XCTFail("3p 分割グループ解析に失敗")
    }
    let split3p = HarnessCLIQuota(
      kind: .agy, state: .loaded, pools: split3pPools, updatedAt: baseDate, isRefreshing: false)
    XCTAssertEqual(
      split3p.applicablePools(forModel: "claude-sonnet-4", hints: .empty).map(\.id), ["claude"])
    XCTAssertEqual(split3p.applicablePools(forModel: "gpt-5", hints: .empty).map(\.id), ["gpt"])
  }

  func testAgyStatusWithMultipleFormalPoolsDropsStaleInferredPoolAndPreservesFormalPartial()
    throws
  {
    let store = makeStore(StubHarnessUsageProvider())
    store.handleSignal(
      .quotaExceeded(
        kind: .agy, model: "gemini-pro", sessionModelHints: nil,
        detail: exceeded(meterId: "primary"), agyAdapterCommand: unsupportedAgyAdapter))
    XCTAssertEqual(store.agyQuota(for: unsupportedAgyAdapter)?.pools.map(\.id), ["gemini"])

    let otherFamilyRaw =
      #"{"pools":[{"poolId":"3p","state":"available","meters":["#
      + #"{"meterId":"primary","usedPercent":15,"window":"PT5H"}]}]}"#
    store.handleSignal(
      .quotaStatusUpdated(
        kind: .agy, status: try decodeStatus(otherFamilyRaw),
        agyAdapterCommand: unsupportedAgyAdapter))
    XCTAssertEqual(
      Set(store.agyQuota(for: unsupportedAgyAdapter)?.pools.map(\.id) ?? []), ["3p", "gemini"])

    let multiFormalRaw =
      #"{"pools":["#
      + #"{"poolId":"gemini-pro","state":"available","meters":["#
      + #"{"meterId":"primary","usedPercent":10,"window":"PT5H"}]},"#
      + #"{"poolId":"gemini-flash","state":"available","meters":["#
      + #"{"meterId":"primary","usedPercent":5,"window":"PT5H"}]}]}"#
    store.handleSignal(
      .quotaStatusUpdated(
        kind: .agy, status: try decodeStatus(multiFormalRaw),
        agyAdapterCommand: unsupportedAgyAdapter))
    let merged = try XCTUnwrap(store.agyQuota(for: unsupportedAgyAdapter))
    XCTAssertEqual(Set(merged.pools.map(\.id)), ["gemini-pro", "gemini-flash", "3p"])
    XCTAssertFalse(merged.exhaustionSummary(forModel: "gemini-pro", hints: .empty).isExhausted)
    XCTAssertFalse(merged.exhaustionSummary(forModel: "gemini-flash", hints: .empty).isExhausted)

    let formalProExceeded =
      #"{"pools":[{"poolId":"gemini-pro","state":"exhausted","meters":["#
      + #"{"meterId":"primary","usedPercent":100,"window":"PT5H"}]}]}"#
    store.handleSignal(
      .quotaStatusUpdated(
        kind: .agy, status: try decodeStatus(formalProExceeded),
        agyAdapterCommand: unsupportedAgyAdapter))
    let flashOnly =
      #"{"pools":[{"poolId":"gemini-flash","state":"available","meters":["#
      + #"{"meterId":"primary","usedPercent":8,"window":"PT5H"}]}]}"#
    store.handleSignal(
      .quotaStatusUpdated(
        kind: .agy, status: try decodeStatus(flashOnly),
        agyAdapterCommand: unsupportedAgyAdapter))
    let afterFormalPartial = try XCTUnwrap(store.agyQuota(for: unsupportedAgyAdapter))
    XCTAssertTrue(
      afterFormalPartial.exhaustionSummary(forModel: "gemini-pro", hints: .empty).isExhausted)
  }

  func testInFlightMultiFormalRefreshPreservesNewerInferredPoolAndConvergesOnNextRefresh() throws {
    let provider = StubHarnessUsageProvider()
    let store = makeStore(provider)
    let gate = AsyncGate()
    defer { gate.release() }
    provider.gates.set([gate])
    let formalPools = [pool("gemini-pro", used: 0.1), pool("gemini-flash", used: 0.05)]
    provider.outcomes.set([.agy: .loaded(pools: formalPools, overage: nil)])

    let inFlight = store.refresh(kinds: [.agy], force: true)
    pumpMain(until: { gate.hasEntered })

    store.handleSignal(
      .quotaExceeded(
        kind: .agy, model: "gemini-pro", sessionModelHints: nil,
        detail: exceeded(meterId: "primary"), agyAdapterCommand: Self.agyAdapter))
    gate.release()
    finish(inFlight)

    let afterInFlight = try XCTUnwrap(store.agyQuota(for: Self.agyAdapter))
    XCTAssertEqual(Set(afterInFlight.pools.map(\.id)), ["gemini-pro", "gemini-flash", "gemini"])
    XCTAssertTrue(
      afterInFlight.exhaustionSummary(forModel: "gemini-pro", hints: .empty).isExhausted)

    finish(store.refresh(kinds: [.agy], force: true))
    let converged = try XCTUnwrap(store.agyQuota(for: Self.agyAdapter))
    XCTAssertEqual(Set(converged.pools.map(\.id)), ["gemini-pro", "gemini-flash"])
    XCTAssertFalse(converged.exhaustionSummary(forModel: "gemini-pro", hints: .empty).isExhausted)
  }

  func testAgyStatusMergePreservesIsPartialWhenCarryingUnreportedPool() throws {
    let provider = StubHarnessUsageProvider()
    let store = makeStore(provider)
    XCTAssertEqual(
      store.applyRuntimeQuotaExceeded(
        kind: .agy, model: "gemini-pro", hints: .empty,
        detail: exceeded(poolId: "gemini-pro", meterId: "primary"),
        agyAdapterCommand: unsupportedAgyAdapter),
      .recordedForModel)
    XCTAssertEqual(store.agyQuota(for: unsupportedAgyAdapter)?.isPartial, true)

    let thirdPartyRaw =
      #"{"pools":[{"poolId":"3p","state":"available","meters":["#
      + #"{"meterId":"primary","usedPercent":15,"window":"PT5H"}]}]}"#
    store.handleSignal(
      .quotaStatusUpdated(
        kind: .agy, status: try decodeStatus(thirdPartyRaw),
        agyAdapterCommand: unsupportedAgyAdapter))
    let afterCrossFamily = try XCTUnwrap(store.agyQuota(for: unsupportedAgyAdapter))
    XCTAssertTrue(afterCrossFamily.isPartial)
    XCTAssertEqual(Set(afterCrossFamily.pools.map(\.id)), ["3p", "gemini-pro"])
    XCTAssertTrue(
      afterCrossFamily.applicablePools(forModel: "gemini-flash", hints: .empty).isEmpty)
    XCTAssertFalse(
      afterCrossFamily.exhaustionSummary(forModel: "gemini-flash", hints: .empty).isExhausted)
    XCTAssertTrue(
      afterCrossFamily.exhaustionSummary(forModel: "gemini-pro", hints: .empty).isExhausted)

    let fullRaw =
      #"{"pools":["#
      + #"{"poolId":"gemini-pro","state":"available","meters":["#
      + #"{"meterId":"primary","usedPercent":20,"window":"PT5H"}]},"#
      + #"{"poolId":"gemini-flash","state":"available","meters":["#
      + #"{"meterId":"primary","usedPercent":10,"window":"PT5H"}]},"#
      + #"{"poolId":"3p","state":"available","meters":["#
      + #"{"meterId":"primary","usedPercent":15,"window":"PT5H"}]}]}"#
    store.handleSignal(
      .quotaStatusUpdated(
        kind: .agy, status: try decodeStatus(fullRaw),
        agyAdapterCommand: unsupportedAgyAdapter))
    let afterFull = try XCTUnwrap(store.agyQuota(for: unsupportedAgyAdapter))
    XCTAssertFalse(afterFull.isPartial)
  }
}

extension HarnessUsageStoreTests {
  func testAgyExceededPoolIdGenericFallbackAndDefaultModelNormalization() throws {
    XCTAssertTrue(HarnessCLIQuota.isAgyDefaultModel(nil))
    XCTAssertTrue(HarnessCLIQuota.isAgyDefaultModel(""))
    XCTAssertTrue(HarnessCLIQuota.isAgyDefaultModel("default"))
    XCTAssertTrue(HarnessCLIQuota.isAgyDefaultModel("DEFAULT"))
    XCTAssertFalse(HarnessCLIQuota.isAgyDefaultModel("gemini-pro"))
    XCTAssertFalse(HarnessCLIQuota.isAgyDefaultModel("unknown-model"))

    let generic = pool("custom", used: 0.2)
    let full = HarnessCLIQuota(
      kind: .agy, state: .loaded, pools: [generic], updatedAt: baseDate, isRefreshing: false,
      isPartial: false)
    let partial = HarnessCLIQuota(
      kind: .agy, state: .loaded, pools: [generic], updatedAt: baseDate, isRefreshing: false,
      isPartial: true)
    let noPool = exceeded(poolId: nil, meterId: "primary")

    XCTAssertEqual(full.agyExceededPoolId(noPool, model: "gemini-pro"), "custom")
    XCTAssertEqual(full.agyExceededPoolId(noPool, model: "unknown-model"), "custom")
    XCTAssertEqual(full.agyExceededPoolId(noPool, model: nil), "custom")
    XCTAssertEqual(full.agyExceededPoolId(noPool, model: "default"), "custom")

    XCTAssertEqual(partial.agyExceededPoolId(noPool, model: "gemini-pro"), "gemini")
    XCTAssertNil(partial.agyExceededPoolId(noPool, model: "unknown-model"))
    XCTAssertEqual(partial.agyExceededPoolId(noPool, model: nil), "gemini")
    XCTAssertEqual(partial.agyExceededPoolId(noPool, model: "default"), "gemini")

    for defaultModel in [nil, "", "default"] as [String?] {
      let store = makeStore(StubHarnessUsageProvider())
      XCTAssertEqual(
        store.applyRuntimeQuotaExceeded(
          kind: .agy, model: defaultModel, hints: .empty, detail: noPool,
          agyAdapterCommand: unsupportedAgyAdapter),
        .recordedForModel)
      let recorded = try XCTUnwrap(store.agyQuota(for: unsupportedAgyAdapter))
      XCTAssertEqual(recorded.pools.map(\.id), ["gemini"])
      let serial = try XCTUnwrap(recorded.pools.first?.fiveHour?.manualRetrySerial)
      let retry = HarnessAgyManualRetry(
        adapter: unsupportedAgyAdapter, model: defaultModel,
        limit: .init(poolId: "gemini", serials: [.fiveHour: serial]))
      XCTAssertTrue(retry.matches("default"))
      XCTAssertTrue(retry.matches(nil))
      XCTAssertTrue(retry.matches("gemini-pro"))
      XCTAssertTrue(retry.matches("fake-small"))
      XCTAssertFalse(retry.matches("claude-sonnet-4"))
      store.handleSignal(.agyRetrySucceeded(retry, completedModel: "default"))
      XCTAssertTrue(store.agyQuota(for: unsupportedAgyAdapter)?.pools.isEmpty == true)
    }
  }

  func testClearManualLimitValidatesCompletedModelPerPoolAndSetsPartialOnPoolRemoval() throws {
    let store = makeStore(StubHarnessUsageProvider())
    let raw =
      #"{"pools":["#
      + #"{"poolId":"claude","state":"exhausted","meters":["#
      + #"{"meterId":"primary","usedPercent":100,"window":"PT5H"}]},"#
      + #"{"poolId":"gpt","state":"available","meters":["#
      + #"{"meterId":"primary","usedPercent":10,"window":"PT5H"}]}]}"#
    store.handleSignal(
      .quotaStatusUpdated(
        kind: .agy, status: try decodeStatus(raw), agyAdapterCommand: unsupportedAgyAdapter))
    let before = try XCTUnwrap(store.agyQuota(for: unsupportedAgyAdapter))
    let claudeSerial = try XCTUnwrap(
      before.pools.first { $0.id == "claude" }?.fiveHour?.manualRetrySerial)
    let claudeRetry = HarnessAgyManualRetry(
      adapter: unsupportedAgyAdapter, model: "claude-sonnet-4",
      limit: .init(poolId: "claude", serials: [.fiveHour: claudeSerial]))
    store.handleSignal(.agyRetrySucceeded(claudeRetry, completedModel: "gpt-5"))
    XCTAssertTrue(
      store.agyQuota(for: unsupportedAgyAdapter)?.exhaustionSummary(
        forModel: "claude-sonnet-4", hints: .empty
      ).isExhausted == true)

    let singleGeminiStore = makeStore(StubHarnessUsageProvider())
    singleGeminiStore.handleSignal(
      .quotaExceeded(
        kind: .agy, model: "default", sessionModelHints: nil, detail: exceeded(meterId: "primary"),
        agyAdapterCommand: unsupportedAgyAdapter))
    let singleSerial = try XCTUnwrap(
      singleGeminiStore.agyQuota(for: unsupportedAgyAdapter)?.pools.first?.fiveHour?
        .manualRetrySerial)
    singleGeminiStore.handleSignal(
      .agyRetrySucceeded(
        .init(
          adapter: unsupportedAgyAdapter, model: nil,
          limit: .init(poolId: "gemini", serials: [.fiveHour: singleSerial])),
        completedModel: "fake-small"))
    XCTAssertTrue(singleGeminiStore.agyQuota(for: unsupportedAgyAdapter)?.pools.isEmpty == true)

    let partialStore = makeStore(StubHarnessUsageProvider())
    let partialRaw =
      #"{"pools":["#
      + #"{"poolId":"gemini","state":"exhausted","meters":["#
      + #"{"meterId":"primary","usedPercent":100,"window":"PT5H"}]},"#
      + #"{"poolId":"custom","state":"available","meters":["#
      + #"{"meterId":"primary","usedPercent":20,"window":"PT5H"}]}]}"#
    partialStore.handleSignal(
      .quotaStatusUpdated(
        kind: .agy, status: try decodeStatus(partialRaw), agyAdapterCommand: unsupportedAgyAdapter))
    let geminiSerial = try XCTUnwrap(
      partialStore.agyQuota(for: unsupportedAgyAdapter)?.pools.first { $0.id == "gemini" }?
        .fiveHour?.manualRetrySerial)
    partialStore.handleSignal(
      .agyRetrySucceeded(
        .init(
          adapter: unsupportedAgyAdapter, model: "gemini-pro",
          limit: .init(poolId: "gemini", serials: [.fiveHour: geminiSerial])),
        completedModel: "gemini-pro"))
    let afterPartial = try XCTUnwrap(partialStore.agyQuota(for: unsupportedAgyAdapter))
    XCTAssertTrue(afterPartial.isPartial)
    XCTAssertEqual(afterPartial.pools.map(\.id), ["custom"])
    XCTAssertTrue(afterPartial.applicablePools(forModel: "gemini-pro", hints: .empty).isEmpty)
  }
}
