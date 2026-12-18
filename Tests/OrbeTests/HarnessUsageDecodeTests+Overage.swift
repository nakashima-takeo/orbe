import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 従量課金枠の分離と、1 モデルに効く全枠の積で見た上限到達の判定。
extension HarnessUsageDecodeTests {
  private func normalize(_ kind: HarnessAgentKind, _ text: String) throws
    -> HarnessQuotaNormalizationResult
  {
    let status = try XCTUnwrap(HarnessACPDecode.quotaStatus(try json(text)))
    return HarnessQuotaNormalizationResult(acpStatus: status, kind: kind)
  }

  /// `claude` の `extra_usage` は定額枠に混ぜず従量課金枠として持ち、使用額が上限額に達したら使い切りとみなす。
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

  /// `codex` の `credits` は、メーターの無い利用可能を無制限として使える扱いにし、残高 0 は使い切りとみなす。
  /// クレジットだけの応答も利用枠ありとして扱う。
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

  /// `claude` のモデルには基本枠とそのモデル専用の週間枠の両方が効き、どちらかが上限なら上限到達とする。
  /// 他モデル専用の枠は効かない。回復時刻は上限中の全ウィンドウが解ける時刻で、1 つでも不明なら不明とする。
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

    let opus = quota(planReset: base + 3_600).exhaustionSummary(forModel: "claude-opus-4-7")
    XCTAssertEqual(opus.applicablePools.map(\.id), ["plan", "seven_day_opus"])
    XCTAssertEqual(opus.exhaustedPools.map(\.id), ["plan", "seven_day_opus"])
    XCTAssertEqual(opus.recoveryAt, base + 7_200, "全ウィンドウが解ける遅い方の時刻")

    let sonnet = quota(planReset: base + 3_600).exhaustionSummary(forModel: "claude-sonnet-4-5")
    XCTAssertEqual(sonnet.applicablePools.map(\.id), ["plan"], "他モデル専用の枠は効かない")

    let unknown = quota(planReset: nil).exhaustionSummary(forModel: "claude-opus-4-7")
    XCTAssertTrue(unknown.isExhausted)
    XCTAssertNil(unknown.recoveryAt, "リセット時刻の不明なウィンドウがあれば回復時刻も不明")
  }
}
