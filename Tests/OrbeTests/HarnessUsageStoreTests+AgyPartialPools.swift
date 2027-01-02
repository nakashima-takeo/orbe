import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessUsageStoreTests {
  private var partialTestUnsupportedAgyAdapter: HarnessAdapterCommand {
    HarnessAdapterCommand(
      executable: "/bin/sh", arguments: ["-c", "--", "agy --mode acp \"$@\"", "_"],
      customAdapterCommand: "agy --mode acp",
      agyLaunch: .init(executable: nil, probePrefix: nil))
  }

  private func decodePartialStatus(_ raw: String) throws -> HarnessACPQuotaStatus {
    try XCTUnwrap(
      HarnessACPDecode.quotaStatus(try XCTUnwrap(HarnessJSONValue.parse(line: Data(raw.utf8)))))
  }

  func testAgyExceededPoolIdDoesNotMisattributePartialDedicatedPool() throws {
    let noPool = exceeded(poolId: nil, meterId: "primary")
    let partialGeminiPro = HarnessCLIQuota(
      kind: .agy, state: .loaded, pools: [pool("gemini-pro", used: 0.2)], updatedAt: baseDate,
      isRefreshing: false, isPartial: true)
    XCTAssertNil(partialGeminiPro.agyExceededPoolId(noPool, model: "gemini-flash"))
    XCTAssertNil(partialGeminiPro.agyExceededPoolId(noPool, model: nil))
    XCTAssertNil(partialGeminiPro.agyExceededPoolId(noPool, model: ""))
    XCTAssertNil(partialGeminiPro.agyExceededPoolId(noPool, model: "default"))
    XCTAssertEqual(partialGeminiPro.agyExceededPoolId(noPool, model: "gemini-pro"), "gemini-pro")

    let partialClaude = HarnessCLIQuota(
      kind: .agy, state: .loaded, pools: [pool("claude", used: 0.2)], updatedAt: baseDate,
      isRefreshing: false, isPartial: true)
    XCTAssertNil(partialClaude.agyExceededPoolId(noPool, model: "gpt-5"))
    XCTAssertEqual(partialClaude.agyExceededPoolId(noPool, model: "claude-sonnet-4"), "claude")

    let partialShared = HarnessCLIQuota(
      kind: .agy, state: .loaded, pools: [pool("gemini", used: 0.2)], updatedAt: baseDate,
      isRefreshing: false, isPartial: true)
    XCTAssertEqual(partialShared.agyExceededPoolId(noPool, model: "gemini-flash"), "gemini")
    XCTAssertEqual(partialShared.agyExceededPoolId(noPool, model: "default"), "gemini")

    try assertPartialDedicatedPoolRemainsHealthyAfterUnidentifiedRuntimeExceeded()
  }

  private func assertPartialDedicatedPoolRemainsHealthyAfterUnidentifiedRuntimeExceeded() throws {
    let store = makeStore(StubHarnessUsageProvider())
    let raw =
      #"{"pools":["#
      + #"{"poolId":"gemini-pro","state":"available","meters":["#
      + #"{"meterId":"primary","usedPercent":20,"window":"PT5H"}]},"#
      + #"{"poolId":"gemini-flash","state":"exhausted","meters":["#
      + #"{"meterId":"primary","usedPercent":100,"window":"PT5H"}]}]}"#
    store.handleSignal(
      .quotaStatusUpdated(
        kind: .agy, status: try decodePartialStatus(raw),
        agyAdapterCommand: partialTestUnsupportedAgyAdapter))
    let before = try XCTUnwrap(store.agyQuota(for: partialTestUnsupportedAgyAdapter))
    let flashSerial = try XCTUnwrap(
      before.pools.first { $0.id == "gemini-flash" }?.fiveHour?.manualRetrySerial)
    store.handleSignal(
      .agyRetrySucceeded(
        .init(
          adapter: partialTestUnsupportedAgyAdapter, model: "gemini-flash",
          limit: .init(poolId: "gemini-flash", serials: [.fiveHour: flashSerial])),
        completedModel: "gemini-flash"))
    XCTAssertEqual(store.agyQuota(for: partialTestUnsupportedAgyAdapter)?.isPartial, true)

    for model in ["gemini-flash", nil, "", "default"] as [String?] {
      XCTAssertEqual(
        store.applyRuntimeQuotaExceeded(
          kind: .agy, model: model, hints: .empty,
          detail: exceeded(poolId: nil, meterId: "primary"),
          agyAdapterCommand: partialTestUnsupportedAgyAdapter),
        .notRecorded)
    }
    let after = try XCTUnwrap(store.agyQuota(for: partialTestUnsupportedAgyAdapter))
    XCTAssertEqual(after.pools.map(\.id), ["gemini-pro"])
    XCTAssertEqual(after.pools.first?.fiveHour?.usedPercent, 20)
    XCTAssertFalse(after.exhaustionSummary(forModel: "gemini-pro", hints: .empty).isExhausted)
  }

  func testAllowedClearPoolIdsProtectsUnconfirmedPartialAndDefaultCompletedDedicatedPools() throws {
    let proExceeded = HarnessQuotaPool(
      id: "gemini-pro", label: nil,
      fiveHour: HarnessQuotaWindow(
        usedFraction: 1, resetsAt: nil, status: .exceeded, manualRetrySerial: 1),
      weekly: nil)
    let flashExceeded = HarnessQuotaPool(
      id: "gemini-flash", label: nil,
      fiveHour: HarnessQuotaWindow(
        usedFraction: 1, resetsAt: nil, status: .exceeded, manualRetrySerial: 2),
      weekly: nil)
    let partialPro = HarnessCLIQuota(
      kind: .agy, state: .loaded, pools: [proExceeded], updatedAt: baseDate,
      isRefreshing: false, isPartial: true)
    let defaultRetry = HarnessAgyManualRetry(
      adapter: partialTestUnsupportedAgyAdapter, model: nil,
      limit: .init(poolId: "gemini-pro", serials: [.fiveHour: 1]))
    XCTAssertEqual(
      defaultRetry.allowedClearPoolIds(in: partialPro, completedModel: "gemini-flash"), [])
    XCTAssertEqual(
      defaultRetry.allowedClearPoolIds(in: partialPro, completedModel: "fake-small"), [])
    XCTAssertEqual(
      defaultRetry.allowedClearPoolIds(in: partialPro, completedModel: "default"), [])
    XCTAssertEqual(
      defaultRetry.allowedClearPoolIds(in: partialPro, completedModel: nil), [])
    XCTAssertEqual(
      defaultRetry.allowedClearPoolIds(in: partialPro, completedModel: "gemini-pro"),
      ["gemini-pro"])

    let fullSplit = HarnessCLIQuota(
      kind: .agy, state: .loaded, pools: [proExceeded, flashExceeded], updatedAt: baseDate,
      isRefreshing: false, isPartial: false)
    let explicitProRetry = HarnessAgyManualRetry(
      adapter: partialTestUnsupportedAgyAdapter, model: "gemini-pro",
      limit: .init(poolId: "gemini-pro", serials: [.fiveHour: 1]))
    XCTAssertEqual(
      explicitProRetry.allowedClearPoolIds(in: fullSplit, completedModel: "default"), [])
    XCTAssertEqual(
      explicitProRetry.allowedClearPoolIds(in: fullSplit, completedModel: nil), [])
    XCTAssertEqual(
      explicitProRetry.allowedClearPoolIds(in: fullSplit, completedModel: "gemini-pro"),
      ["gemini-pro"])
  }

  func testPoolLimitIsCoveredPermitsShrinkingReachedPeriodsAndRejectsAdditionsOrChanges() {
    let bothPeriods = HarnessAgyManualRetry.Limit(
      poolId: "gemini", serials: [.fiveHour: 10, .weekly: 20])
    let fiveHourOnly = HarnessAgyManualRetry.Limit(poolId: "gemini", serials: [.fiveHour: 10])
    let weeklyOnly = HarnessAgyManualRetry.Limit(poolId: "gemini", serials: [.weekly: 20])
    let updatedFiveHour = HarnessAgyManualRetry.Limit(poolId: "gemini", serials: [.fiveHour: 11])
    let emptyPeriods = HarnessAgyManualRetry.Limit(poolId: "gemini", serials: [:])

    XCTAssertTrue(fiveHourOnly.isCovered(by: bothPeriods))
    XCTAssertTrue(weeklyOnly.isCovered(by: bothPeriods))
    XCTAssertTrue(bothPeriods.isCovered(by: bothPeriods))
    XCTAssertFalse(bothPeriods.isCovered(by: fiveHourOnly))
    XCTAssertFalse(updatedFiveHour.isCovered(by: bothPeriods))
    XCTAssertFalse(emptyPeriods.isCovered(by: bothPeriods))
  }

  func testLoadedAgyMarksIsPartialOnNewPoolAdditionPartialStatusAndQueryCarryover() throws {
    let thirdPartyRaw =
      #"{"pools":[{"poolId":"3p","state":"available","meters":["#
      + #"{"meterId":"primary","usedPercent":15,"window":"PT5H"}]}]}"#
    let geminiProRaw =
      #"{"pools":[{"poolId":"gemini-pro","state":"exhausted","meters":["#
      + #"{"meterId":"primary","usedPercent":100,"window":"PT5H"}]}]}"#

    try assertUnsupportedLimitAdditionAndConvergence(thirdPartyRaw: thirdPartyRaw)

    let statusStore = makeStore(StubHarnessUsageProvider())
    statusStore.handleSignal(
      .quotaStatusUpdated(
        kind: .agy, status: try decodePartialStatus(thirdPartyRaw),
        agyAdapterCommand: partialTestUnsupportedAgyAdapter))
    statusStore.handleSignal(
      .quotaStatusUpdated(
        kind: .agy, status: try decodePartialStatus(geminiProRaw),
        agyAdapterCommand: partialTestUnsupportedAgyAdapter))
    let afterStatusAdd = try XCTUnwrap(statusStore.agyQuota(for: partialTestUnsupportedAgyAdapter))
    XCTAssertTrue(afterStatusAdd.isPartial)
    XCTAssertTrue(afterStatusAdd.applicablePools(forModel: "gemini-flash", hints: .empty).isEmpty)

    try assertQueryCarryoverPreservesPartialAndFullPoolsConverge(thirdPartyRaw: thirdPartyRaw)
  }

  private func assertUnsupportedLimitAdditionAndConvergence(thirdPartyRaw: String) throws {
    let limitStore = makeStore(StubHarnessUsageProvider())
    limitStore.handleSignal(
      .quotaStatusUpdated(
        kind: .agy, status: try decodePartialStatus(thirdPartyRaw),
        agyAdapterCommand: partialTestUnsupportedAgyAdapter))
    XCTAssertEqual(limitStore.agyQuota(for: partialTestUnsupportedAgyAdapter)?.isPartial, false)
    XCTAssertEqual(
      limitStore.applyRuntimeQuotaExceeded(
        kind: .agy, model: "gemini-pro", hints: .empty,
        detail: exceeded(poolId: "gemini-pro", meterId: "primary"),
        agyAdapterCommand: partialTestUnsupportedAgyAdapter),
      .recordedForModel)
    let afterLimitAdd = try XCTUnwrap(limitStore.agyQuota(for: partialTestUnsupportedAgyAdapter))
    XCTAssertTrue(afterLimitAdd.isPartial)
    XCTAssertTrue(afterLimitAdd.applicablePools(forModel: "gemini-flash", hints: .empty).isEmpty)
    let limitSerial = try XCTUnwrap(
      afterLimitAdd.pools.first { $0.id == "gemini-pro" }?.fiveHour?.manualRetrySerial)

    let fullRaw =
      #"{"pools":["#
      + #"{"poolId":"gemini-pro","state":"exhausted","meters":["#
      + #"{"meterId":"primary","usedPercent":100,"window":"PT5H"}]},"#
      + #"{"poolId":"gemini-flash","state":"available","meters":["#
      + #"{"meterId":"primary","usedPercent":10,"window":"PT5H"}]},"#
      + #"{"poolId":"3p","state":"available","meters":["#
      + #"{"meterId":"primary","usedPercent":15,"window":"PT5H"}]}]}"#
    limitStore.handleSignal(
      .quotaStatusUpdated(
        kind: .agy, status: try decodePartialStatus(fullRaw),
        agyAdapterCommand: partialTestUnsupportedAgyAdapter))
    let convergedUnsupported = try XCTUnwrap(
      limitStore.agyQuota(for: partialTestUnsupportedAgyAdapter))
    XCTAssertFalse(convergedUnsupported.isPartial)
    XCTAssertEqual(
      convergedUnsupported.pools.first { $0.id == "gemini-pro" }?.fiveHour?.manualRetrySerial,
      limitSerial)

    limitStore.handleSignal(
      .quotaStatusUpdated(
        kind: .agy, status: try decodePartialStatus(thirdPartyRaw),
        agyAdapterCommand: partialTestUnsupportedAgyAdapter))
    let afterKnownOnly = try XCTUnwrap(limitStore.agyQuota(for: partialTestUnsupportedAgyAdapter))
    XCTAssertFalse(afterKnownOnly.isPartial)
    XCTAssertEqual(Set(afterKnownOnly.pools.map(\.id)), ["3p", "gemini-pro", "gemini-flash"])
  }

  private func assertQueryCarryoverPreservesPartialAndFullPoolsConverge(
    thirdPartyRaw: String
  ) throws {
    let provider = StubHarnessUsageProvider()
    let store = makeStore(provider)
    let gate = AsyncGate()
    defer { gate.release() }
    provider.outcomes.set([.agy: .loaded(pools: [pool("3p", used: 0.15)], overage: nil)])
    finish(store.refresh(kinds: [.agy], force: true))
    XCTAssertEqual(store.agyQuota(for: Self.agyAdapter)?.isPartial, false)

    provider.gates.set([gate])
    let inFlight = store.refresh(kinds: [.agy], force: true)
    pumpMain(until: { gate.hasEntered })
    store.handleSignal(
      .quotaExceeded(
        kind: .agy, model: "gemini-pro", sessionModelHints: nil,
        detail: exceeded(poolId: "gemini-pro", meterId: "primary"),
        agyAdapterCommand: Self.agyAdapter))
    gate.release()
    finish(inFlight)
    let afterQueryCarry = try XCTUnwrap(store.agyQuota(for: Self.agyAdapter))
    XCTAssertTrue(afterQueryCarry.isPartial)
    XCTAssertEqual(Set(afterQueryCarry.pools.map(\.id)), ["3p", "gemini-pro"])
    XCTAssertTrue(afterQueryCarry.applicablePools(forModel: "gemini-flash", hints: .empty).isEmpty)

    let fullRaw =
      #"{"pools":["#
      + #"{"poolId":"gemini-pro","state":"exhausted","meters":["#
      + #"{"meterId":"primary","usedPercent":100,"window":"PT5H"}]},"#
      + #"{"poolId":"gemini-flash","state":"available","meters":["#
      + #"{"meterId":"primary","usedPercent":10,"window":"PT5H"}]},"#
      + #"{"poolId":"3p","state":"available","meters":["#
      + #"{"meterId":"primary","usedPercent":15,"window":"PT5H"}]}]}"#
    store.handleSignal(
      .quotaStatusUpdated(
        kind: .agy, status: try decodePartialStatus(fullRaw),
        agyAdapterCommand: Self.agyAdapter))
    let converged = try XCTUnwrap(store.agyQuota(for: Self.agyAdapter))
    XCTAssertFalse(converged.isPartial)

    store.handleSignal(
      .quotaStatusUpdated(
        kind: .agy, status: try decodePartialStatus(thirdPartyRaw),
        agyAdapterCommand: Self.agyAdapter))
    let afterKnownOnly = try XCTUnwrap(store.agyQuota(for: Self.agyAdapter))
    XCTAssertFalse(afterKnownOnly.isPartial)
    XCTAssertEqual(Set(afterKnownOnly.pools.map(\.id)), ["3p", "gemini-pro", "gemini-flash"])
  }

  func testSingleFormalStatusOnlySupersedesMatchingInferredDedicatedPool() throws {
    let provider = StubHarnessUsageProvider()
    let store = makeStore(provider)
    let json = """
      {"status":"SUCCESS","command":{"name":"usage","data":{"groups":[
        {"name":"Gemini Pro","buckets":[{"window":"5h","remaining_fraction":0.0}]},
        {"name":"Gemini Flash","buckets":[{"window":"5h","remaining_fraction":0.0}]},
        {"name":"Claude","buckets":[{"window":"5h","remaining_fraction":0.0}]},
        {"name":"GPT","buckets":[{"window":"5h","remaining_fraction":0.2}]}
      ]}}}
      """
    guard case .pools(let parsed) = HarnessAgyUsageParse.parse(Data(json.utf8)) else {
      return XCTFail("グループ解析に失敗")
    }
    provider.outcomes.set([.agy: .loaded(pools: parsed, overage: nil)])
    finish(store.refresh(kinds: [.agy], force: true))

    let proAvailableRaw =
      #"{"pools":[{"poolId":"gemini-pro","state":"available","meters":["#
      + #"{"meterId":"primary","usedPercent":25,"window":"PT5H"}]}]}"#
    store.handleSignal(
      .quotaStatusUpdated(
        kind: .agy, status: try decodePartialStatus(proAvailableRaw),
        agyAdapterCommand: Self.agyAdapter))
    let afterGemini = try XCTUnwrap(store.agyQuota(for: Self.agyAdapter))
    XCTAssertFalse(afterGemini.isPartial)
    XCTAssertFalse(afterGemini.pools.contains { $0.id == "gemini pro" })
    XCTAssertTrue(afterGemini.pools.contains { $0.id == "gemini-pro" })
    XCTAssertTrue(afterGemini.pools.contains { $0.id == "gemini flash" })
    XCTAssertFalse(afterGemini.exhaustionSummary(forModel: "gemini-pro", hints: .empty).isExhausted)
    XCTAssertTrue(
      afterGemini.exhaustionSummary(forModel: "gemini-flash", hints: .empty).isExhausted)

    let claudeAvailableRaw =
      #"{"pools":[{"poolId":"claude","state":"available","meters":["#
      + #"{"meterId":"primary","usedPercent":10,"window":"PT5H"}]}]}"#
    store.handleSignal(
      .quotaStatusUpdated(
        kind: .agy, status: try decodePartialStatus(claudeAvailableRaw),
        agyAdapterCommand: Self.agyAdapter))
    let afterThirdParty = try XCTUnwrap(store.agyQuota(for: Self.agyAdapter))
    XCTAssertFalse(afterThirdParty.isPartial)
    XCTAssertTrue(afterThirdParty.pools.contains { $0.id == "gpt" })
    XCTAssertEqual(
      afterThirdParty.pools.first { $0.id == "gpt" }?.fiveHour?.usedPercent, 80)
  }
}
