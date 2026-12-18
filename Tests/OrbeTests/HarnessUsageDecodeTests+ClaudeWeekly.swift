import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessUsageDecodeTests {
  /// `claude` の週間枠の代表は、`quota/status` と `_claude/rateLimit` のどちらの経路でも、届いた順に依らず
  /// `seven_day` を優先し、`seven_day_overage_included` は `seven_day` が無い・失効したときだけ使う。
  func testClaudeWeeklyPrefersStandardOverOverageIncludedOnBothRoutes() throws {
    for meters in [
      [
        meter("seven_day", 40, window: "P7D"),
        meter("seven_day_overage_included", 90, window: "P7D"),
      ],
      [
        meter("seven_day_overage_included", 90, window: "P7D"),
        meter("seven_day", 40, window: "P7D"),
      ],
    ] {
      let pools = HarnessQuotaPool.from(
        acpStatus: HarnessACPQuotaStatus(pools: [pool("plan", meters: meters)]), kind: .claude)
      XCTAssertEqual(pools.first?.weekly?.usedPercent, 40, "quota/status はメーターの並びに依らない")
    }
    let onlyOverage = HarnessQuotaPool.from(
      acpStatus: HarnessACPQuotaStatus(pools: [
        pool("plan", meters: [meter("seven_day_overage_included", 90, window: "P7D")])
      ]),
      kind: .claude)
    XCTAssertEqual(onlyOverage.first?.weekly?.usedPercent, 90, "seven_day が無ければ超過分込みを使う")

    func patch(
      _ type: String, _ utilization: Double, resetsAt: Date? = nil, to pools: [HarnessQuotaPool]
    )
      throws -> [HarnessQuotaPool]
    {
      try XCTUnwrap(
        HarnessQuotaPool.applyingClaudeRateLimit(
          HarnessACPClaudeRateLimit(
            rateLimitType: type, status: .ok, utilization: utilization, resetsAt: resetsAt),
          to: pools))
    }
    let now = Date(timeIntervalSince1970: 1_000)
    let standardFirst = try patch(
      "seven_day_overage_included", 0.9,
      to: try patch("seven_day", 0.4, resetsAt: now + 60, to: []))
    let overageFirst = try patch(
      "seven_day", 0.4, resetsAt: now + 60, to: try patch("seven_day_overage_included", 0.9, to: [])
    )
    XCTAssertEqual(standardFirst, overageFirst, "rateLimit は届いた順に依らない")
    XCTAssertEqual(standardFirst.first?.weekly?.usedPercent, 40)
    let refreshed = try patch(
      "seven_day_overage_included", 0.95, to: try patch("seven_day_overage_included", 0.9, to: []))
    XCTAssertEqual(refreshed.first?.weekly?.usedPercent, 95, "超過分込みだけのときは最新値へ更新する")
    XCTAssertEqual(
      standardFirst.first?.pruningExpired(at: now + 61)?.weekly?.usedPercent, 90,
      "seven_day が失効したら超過分込みへ戻る")

    let merged = try patch(
      "seven_day_overage_included", 0.9,
      to: pools(fromStatus: [meter("seven_day", 40, window: "P7D")]))
    XCTAssertEqual(
      merged.first?.weekly?.usedPercent, 40, "quota/status の seven_day を rateLimit の超過分込みで上書きしない")
  }

  private func pools(fromStatus meters: [HarnessACPQuotaMeter]) -> [HarnessQuotaPool] {
    HarnessQuotaPool.from(
      acpStatus: HarnessACPQuotaStatus(pools: [pool("plan", meters: meters)]), kind: .claude)
  }
}
