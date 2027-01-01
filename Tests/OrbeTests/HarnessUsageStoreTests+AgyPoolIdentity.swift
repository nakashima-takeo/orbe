import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessUsageStoreTests {
  private func namedGeminiPool() throws -> HarnessQuotaPool {
    let json = """
      {"status":"SUCCESS","command":{"name":"usage","data":{"groups":[
        {"name":"Gemini Models","buckets":[{"window":"5h","remaining_fraction":0.9},
          {"window":"weekly","remaining_fraction":0.6}]}
      ]}}}
      """
    guard case .pools(let pools) = HarnessAgyUsageParse.parse(Data(json.utf8)) else {
      return try XCTUnwrap(nil, "使用量の復号失敗")
    }
    return try XCTUnwrap(pools.first)
  }

  func testAgyNamedQueryAndFormalStatusResolveToOnePoolInEitherOrder() throws {
    let named = try namedGeminiPool()
    let raw =
      #"{"pools":[{"poolId":"gemini","state":"exhausted","meters":["#
      + #"{"meterId":"primary","usedPercent":100,"window":"PT5H"}]}]}"#
    let status = try XCTUnwrap(
      HarnessACPDecode.quotaStatus(
        try XCTUnwrap(HarnessJSONValue.parse(line: Data(raw.utf8)))))
    for statusFirst in [false, true] {
      let provider = StubHarnessUsageProvider()
      let store = makeStore(provider)
      let gate = AsyncGate()
      defer { gate.release() }
      provider.gates.set([gate])
      provider.outcomes.set([.agy: .loaded(pools: [named], overage: nil)])
      let request = store.refresh(kinds: [.agy])
      pumpMain(until: { gate.hasEntered })
      func notify() {
        store.handleSignal(
          .quotaStatusUpdated(kind: .agy, status: status, agyAdapterCommand: Self.agyAdapter))
      }
      if statusFirst { notify() }
      gate.release()
      finish(request)
      if !statusFirst { notify() }
      let quota = try XCTUnwrap(store.agyQuota(for: Self.agyAdapter))
      XCTAssertEqual(quota.pools.map(\.id), ["gemini"])
      XCTAssertEqual(quota.pools.first?.fiveHour?.usedPercent, 100)
      XCTAssertEqual(quota.pools.first?.weekly?.usedPercent, 40)
      XCTAssertTrue(quota.exhaustionSummary(forModel: "gemini-pro", hints: .empty).isExhausted)
      finish(store.refresh(kinds: [.agy]))
      XCTAssertEqual(store.agyQuota(for: Self.agyAdapter)?.pools.first?.fiveHour?.usedPercent, 10)
    }
  }

  func testAgyLimitWithoutIDKeepsTheConfirmedPoolWhenQueryOnlyHasAName() throws {
    let provider = StubHarnessUsageProvider()
    let store = makeStore(provider)
    provider.outcomes.set([.agy: .loaded(pools: [pool("gemini")], overage: nil)])
    finish(store.refresh(kinds: [.agy]))
    let gate = AsyncGate()
    defer { gate.release() }
    provider.gates.set([gate])
    provider.outcomes.set([.agy: .loaded(pools: [try namedGeminiPool()], overage: nil)])
    let request = store.refresh(kinds: [.agy])
    pumpMain(until: { gate.hasEntered })
    store.handleSignal(
      .quotaExceeded(
        kind: .agy, model: "gemini-pro", sessionModelHints: nil,
        detail: exceeded(meterId: "primary"), agyAdapterCommand: Self.agyAdapter))
    gate.release()
    finish(request)
    let quota = try XCTUnwrap(store.agyQuota(for: Self.agyAdapter))
    XCTAssertEqual(quota.pools.map(\.id), ["gemini"])
    XCTAssertEqual(quota.pools.first?.fiveHour?.usedPercent, 100)
    XCTAssertEqual(quota.pools.first?.weekly?.usedPercent, 40)
  }

  func testFormalRuntimeExceededPromotesInferredPoolAndInheritsFutureResetAndSlot() throws {
    let future = baseDate + 600
    let weeklyNamed = HarnessQuotaPool(
      id: "gemini models", label: "Gemini Models", fiveHour: nil,
      weekly: HarnessQuotaWindow(usedFraction: 0.4, resetsAt: future, status: nil),
      isInferredID: true)
    let verified = HarnessCLIQuota(
      kind: .agy, state: .loaded, pools: [weeklyNamed], updatedAt: baseDate, isRefreshing: false)
    let patched = try XCTUnwrap(
      verified.applyingRuntimeExceeded(
        exceeded(poolId: "gemini"), model: "gemini-pro", hints: .empty, at: baseDate,
        manualRetrySerial: 99))
    XCTAssertEqual(patched.pools.map(\.id), ["gemini"])
    XCTAssertEqual(patched.pools.first?.isInferredID, false)
    XCTAssertEqual(patched.pools.first?.label, "Gemini Models")
    XCTAssertNil(patched.pools.first?.fiveHour)
    XCTAssertEqual(patched.pools.first?.weekly?.usedPercent, 100)
    XCTAssertEqual(patched.pools.first?.weekly?.resetsAt, future)
    XCTAssertNil(patched.pools.first?.weekly?.manualRetrySerial)
    XCTAssertTrue(
      patched.exhaustionSummary(forModel: "gemini-pro", hints: .empty, at: baseDate).isExhausted)

    let created = try XCTUnwrap(
      HarnessCLIQuota.idle(.agy).applyingRuntimeExceeded(
        exceeded(), model: "gemini-pro", hints: .empty, at: baseDate))
    XCTAssertEqual(created.pools.first?.id, "gemini")
    XCTAssertEqual(created.pools.first?.isInferredID, true)
  }

  func testMultipleSameFamilyPoolsAreNeitherMatchedNorInferred() {
    let first = pool("gemini-pro", used: 0.2)
    let second = pool("gemini-flash", used: 0.3)
    let quota = HarnessCLIQuota(
      kind: .agy, state: .loaded, pools: [first, second], updatedAt: baseDate, isRefreshing: false)
    XCTAssertNil(quota.agyExceededPoolId(exceeded(), model: "gemini-pro"))
    let inferred = HarnessQuotaPool(
      id: "gemini", label: nil, fiveHour: first.fiveHour, weekly: nil, isInferredID: true)
    XCTAssertNil([first, second].matching(inferred))
  }

  func testSinglePoolACPStatusAfterQueryPreservesUnreportedExhaustedPool() throws {
    let provider = StubHarnessUsageProvider()
    let store = makeStore(provider)
    let geminiExhausted = pool("gemini", used: 1)
    let thirdPartyOk = pool("3p", used: 0.1)
    provider.outcomes.set([.agy: .loaded(pools: [geminiExhausted, thirdPartyOk], overage: nil)])
    finish(store.refresh(kinds: [.agy]))

    let raw =
      #"{"pools":[{"poolId":"3p","state":"available","meters":["#
      + #"{"meterId":"primary","usedPercent":20,"window":"PT5H"}]}]}"#
    let status = try XCTUnwrap(
      HarnessACPDecode.quotaStatus(
        try XCTUnwrap(HarnessJSONValue.parse(line: Data(raw.utf8)))))
    store.handleSignal(
      .quotaStatusUpdated(kind: .agy, status: status, agyAdapterCommand: Self.agyAdapter))
    let quota = try XCTUnwrap(store.agyQuota(for: Self.agyAdapter))
    XCTAssertTrue(quota.exhaustionSummary(forModel: "gemini-pro", hints: .empty).isExhausted)
    XCTAssertEqual(quota.pools.first { $0.id == "3p" }?.fiveHour?.usedPercent, 20)
  }

  func testOlderInferredQueryPreservesNewerInferredRuntimeLimit() throws {
    let provider = StubHarnessUsageProvider()
    let store = makeStore(provider)
    let gate = AsyncGate()
    defer { gate.release() }
    provider.gates.set([gate])
    provider.outcomes.set([.agy: .loaded(pools: [try namedGeminiPool()], overage: nil)])
    let request = store.refresh(kinds: [.agy])
    pumpMain(until: { gate.hasEntered })
    store.handleSignal(
      .quotaExceeded(
        kind: .agy, model: "gemini-pro", sessionModelHints: nil,
        detail: exceeded(meterId: "primary"), agyAdapterCommand: Self.agyAdapter))
    gate.release()
    finish(request)
    let quota = try XCTUnwrap(store.agyQuota(for: Self.agyAdapter))
    XCTAssertEqual(quota.pools.map(\.id), ["gemini"])
    XCTAssertEqual(quota.pools.first?.fiveHour?.usedPercent, 100)
    XCTAssertEqual(quota.pools.first?.weekly?.usedPercent, 40)
  }
}
