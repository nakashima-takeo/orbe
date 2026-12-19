import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 優先順の行・ピッカー見出しの状態表示と、役割あり子の起動拒否文が示す窓と回復時刻。
///
/// 壊れると何が起きるか: 週間枠の上限で数日使えない候補に、到達していない 5 時間枠の解除までの残り時間を
/// 表示する。子の起動拒否文が回復の決め手でない窓を上限として案内し、利用者が待つべき時間を誤る。
@MainActor
final class HarnessFallbackPresentationTests: OrbeTestCase {
  private typealias Fixture = HarnessFallbackFixtures

  private let l10n = LocalizationStore(language: .ja)

  private func plan(
    fiveHour: (percent: Int, resetsIn: TimeInterval?),
    weekly: (percent: Int, resetsIn: TimeInterval?)
  ) -> HarnessQuotaPool {
    HarnessQuotaPool(
      id: "plan", label: nil,
      fiveHour: Fixture.window(fiveHour.percent, resetsIn: fiveHour.resetsIn),
      weekly: Fixture.window(weekly.percent, resetsIn: weekly.resetsIn))
  }

  private func statusTexts(_ pool: HarnessQuotaPool) -> [String] {
    let policy = Fixture.policy(quotas: [Fixture.quota(.claude, pools: [pool])])
    let evaluation = HarnessFallbackEvaluator.evaluate(
      kind: .claude, model: "claude-opus-4-6", policy: policy)
    return [
      HarnessFallbackStatusText.candidate(evaluation, policy: policy, l10n: l10n).text,
      HarnessFallbackStatusText.pool(pool, kind: .claude, policy: policy, l10n: l10n).text,
    ]
  }

  /// 優先順の行とピッカー見出しは、到達した窓のうち解除が最も遅い窓の残り時間を示し、それが不明なら括弧ごと省く。
  func testStatusTextShowsRecoveryOfLatestReachedWindowOnly() {
    XCTAssertEqual(
      statusTexts(plan(fiveHour: (10, 1_200), weekly: (100, 259_200))),
      ["上限 (3d 0h)", "上限 (3d 0h)"], "到達していない 5 時間枠の解除時刻を使わない")
    XCTAssertEqual(
      statusTexts(plan(fiveHour: (100, 1_200), weekly: (100, nil))),
      ["上限", "上限"], "解除時刻不明の到達窓があれば残り時間を示さない")
  }

  /// 役割あり子の起動拒否文は、候補ごとに回復の決め手となる窓・温存・アダプタ未導入を示し、最短回復時刻を添える。
  func testChildErrorNamesLimitingWindowOfEachCandidate() {
    let chain = [
      Fixture.candidate(.claude, "claude-opus-4-6"), Fixture.candidate(.codex, "gpt-5.4"),
      Fixture.candidate(.agy, "gemini-3-pro"),
    ]
    func message(weeklyResetsIn: TimeInterval?) -> String {
      let policy = Fixture.policy(
        reserved: [HarnessQuotaPoolKey(kind: .codex, poolId: "codex")],
        quotas: [
          Fixture.quota(
            .claude, pools: [plan(fiveHour: (30, 3_600), weekly: (100, weeklyResetsIn))])
        ],
        available: [.claude, .codex])
      return HarnessMessages.fallbackExhaustedChildError(
        role: "reviewer",
        resolution: HarnessFallbackEvaluator.resolve(chain: chain, policy: policy),
        now: Fixture.now)
    }

    XCTAssertEqual(
      message(weeklyResetsIn: 259_200),
      """
      役割「reviewer」のフォールバック優先順に利用可能な候補がないため、子エージェントを起動できません（最短回復 3d 0h）。
      1. claude/claude-opus-4-6 — 7d 上限（3d 0h）
      2. codex/gpt-5.4 — 温存中
      3. agy/gemini-3-pro — ACP アダプタ未導入
      """)
    XCTAssertEqual(
      message(weeklyResetsIn: nil),
      """
      役割「reviewer」のフォールバック優先順に利用可能な候補がないため、子エージェントを起動できません。
      1. claude/claude-opus-4-6 — 7d 上限
      2. codex/gpt-5.4 — 温存中
      3. agy/gemini-3-pro — ACP アダプタ未導入
      """)
  }
}
