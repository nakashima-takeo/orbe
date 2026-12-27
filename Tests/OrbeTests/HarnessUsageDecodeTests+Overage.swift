import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessUsageDecodeTests {
  private func normalize(_ kind: HarnessAgentKind, _ text: String) throws
    -> HarnessQuotaNormalizationResult
  {
    let status = try XCTUnwrap(HarnessACPDecode.quotaStatus(try json(text)))
    return HarnessQuotaNormalizationResult(acpStatus: status, kind: kind)
  }

  func testClaudeExtraUsageIsKeptAsOverageApartFromPlan() throws {
    let result = try normalize(
      .claude,
      #"{"pools":[{"poolId":"plan","state":"available","meters":["#
        + #"{"meterId":"five_hour","usedPercent":40,"window":"PT5H"}]},"#
        + #"{"poolId":"extra_usage","state":"available","meters":["#
        + #"{"meterId":"monthly_cap","used":50,"limit":50,"unit":"USD"}]}]}"#)

    XCTAssertEqual(result.pools.map(\.id), ["plan"])
    let overage = try XCTUnwrap(result.overage)
    XCTAssertEqual(overage.poolId, "extra_usage")
    XCTAssertEqual(overage.availability, .exhausted)
    XCTAssertEqual(overage.meters.map(\.id), ["monthly_cap"])
    XCTAssertEqual(overage.meters.first?.usedFraction, 1)
    XCTAssertEqual(overage.meters.first?.unit, "USD")
  }

  func testCodexCreditsUnlimitedAndZeroBalance() throws {
    let unlimited = try normalize(
      .codex, #"{"pools":[{"poolId":"credits","state":"available","meters":[]}]}"#)
    XCTAssertEqual(unlimited.pools, [])
    XCTAssertEqual(unlimited.overage?.availability, .available)
    XCTAssertEqual(unlimited.overage?.isUnlimited, true)
    XCTAssertTrue(unlimited.hasQuota, "クレジットだけでも利用枠ありとして確定する")

    let empty = try normalize(
      .codex,
      #"{"pools":[{"poolId":"credits","state":"available","meters":["#
        + #"{"meterId":"balance","remaining":0,"unit":"credits"}]}]}"#)
    XCTAssertEqual(empty.overage?.availability, .exhausted)
    XCTAssertEqual(empty.overage?.isUnlimited, false)
  }

  func testExhaustionSummaryCombinesAllPoolsOfTheModel() {
    let base = Date(timeIntervalSince1970: 1_800_000_000)
    func window(_ used: Double, resetsAt: Date?) -> HarnessQuotaWindow? {
      HarnessQuotaWindow(usedFraction: used, resetsAt: resetsAt, status: nil)
    }
    func quota(planReset: Date?) -> HarnessCLIQuota {
      HarnessCLIQuota(
        kind: .claude, state: .loaded,
        pools: [
          HarnessQuotaPool(
            id: "plan", label: nil, fiveHour: window(1, resetsAt: planReset),
            weekly: window(0.3, resetsAt: nil)),
          HarnessQuotaPool(
            id: "seven_day_opus", label: "Opus weekly", fiveHour: nil,
            weekly: window(1, resetsAt: base + 7_200)),
        ],
        updatedAt: nil, isRefreshing: false)
    }

    let opus = quota(planReset: base + 3_600).exhaustionSummary(
      forModel: "claude-opus-4-7", hints: .empty)
    XCTAssertEqual(opus.applicablePools.map(\.id), ["plan", "seven_day_opus"])
    XCTAssertEqual(opus.exhaustedPools.map(\.id), ["plan", "seven_day_opus"])
    XCTAssertEqual(opus.recoveryAt, base + 7_200, "全ウィンドウが解ける遅い方の時刻")

    let sonnet = quota(planReset: base + 3_600).exhaustionSummary(
      forModel: "claude-sonnet-4-5", hints: .empty)
    XCTAssertEqual(sonnet.applicablePools.map(\.id), ["plan"], "他モデル専用の枠は効かない")

    let unknown = quota(planReset: nil).exhaustionSummary(
      forModel: "claude-opus-4-7", hints: .empty)
    XCTAssertTrue(unknown.isExhausted)
    XCTAssertNil(unknown.recoveryAt, "リセット時刻の不明なウィンドウがあれば回復時刻も不明")
  }
}
