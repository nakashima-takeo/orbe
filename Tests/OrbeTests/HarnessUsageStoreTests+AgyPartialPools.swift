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
}
