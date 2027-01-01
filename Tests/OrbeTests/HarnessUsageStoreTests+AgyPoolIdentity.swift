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
}
