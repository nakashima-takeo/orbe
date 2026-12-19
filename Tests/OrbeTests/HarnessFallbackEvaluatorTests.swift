import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 起動時フォールバックの評価器（`HarnessFallbackEvaluator`）と起動時解決（`HarnessFallbackResolver`）の契約——
/// 複数プールの積・退避しきい値・未取得を含む温存・従量課金枠の方針・実行時拒否が効くモデルの範囲（拒否のスコープとなったプールを含むモデルだけ）・
/// 親の初回送信と役割あり子の起動の解決順——を守る。
///
/// 壊れると何が起きるか。モデル専用の週間枠が上限でも同じモデルで起動して即座に失敗する。温存したプールを
/// 使用量の取得前に消費する。従量課金枠を使わない方針なのに課金が発生する、または使う方針なのに退避する。
/// `Opus` 専用枠の拒否で `Sonnet` まで避ける。全候補が使えないのに黙って別の CLI で起動する。
final class HarnessFallbackEvaluatorTests: OrbeTestCase {
  private typealias Fixture = HarnessFallbackFixtures

  /// モデルに効く全プール（基本枠とモデル専用枠）の積で判定し、しきい値で到達プールと上限到達を区別する。
  func testEvaluatesProductOfApplicablePoolsAgainstThreshold() {
    let quota = Fixture.quota(
      .claude,
      pools: [Fixture.pool("plan", fiveHour: 50), Fixture.pool("seven_day_opus", weekly: 96)])

    let limitOnly = HarnessFallbackEvaluator.evaluate(
      kind: .claude, model: "claude-opus-4-6", policy: Fixture.policy(quotas: [quota]))
    XCTAssertEqual(limitOnly.applicablePools.map(\.id), ["plan", "seven_day_opus"])
    XCTAssertTrue(limitOnly.isUsable, "100%（上限のみ）では 96% の枠で退避しない")

    let percent95 = HarnessFallbackEvaluator.evaluate(
      kind: .claude, model: "claude-opus-4-6",
      policy: Fixture.policy(threshold: .percent95, quotas: [quota]))
    guard
      case .quotaReached(
        let reached, let isHardLimit, let limitingSlot, let recoveryAt, let overageExhausted) =
        percent95.unavailability
    else { return XCTFail("95% では到達: \(percent95)") }
    XCTAssertEqual(reached.map(\.id), ["seven_day_opus"], "到達したのはモデル専用枠だけ")
    XCTAssertFalse(isHardLimit, "上限未満の到達は上限到達ではない")
    XCTAssertEqual(limitingSlot, .weekly)
    XCTAssertEqual(recoveryAt, Fixture.now.addingTimeInterval(3_600))
    XCTAssertFalse(overageExhausted)

    let sonnet = HarnessFallbackEvaluator.evaluate(
      kind: .claude, model: "claude-sonnet-4-6",
      policy: Fixture.policy(threshold: .percent95, quotas: [quota]))
    XCTAssertTrue(sonnet.isUsable, "Opus 専用枠の到達は Sonnet に効かない")

    let exhausted = Fixture.quota(
      .claude, pools: [Fixture.pool("plan", fiveHour: 100, resetsIn: nil)])
    let hard = HarnessFallbackEvaluator.evaluate(
      kind: .claude, model: nil, policy: Fixture.policy(quotas: [exhausted]))
    guard case .quotaReached(_, true, _, nil, _) = hard.unavailability else {
      return XCTFail("解除時刻不明の上限到達: \(hard)")
    }
  }

  /// 温存はしきい値より優先し、使用量を未取得のプールでもモデルに効くなら温存を保つ。アダプタ不可はさらに優先する。
  func testReservationHoldsForUnfetchedPoolsAndAdapterAvailabilityComesFirst() {
    let reserved: Set<HarnessQuotaPoolKey> = [
      HarnessQuotaPoolKey(kind: .claude, poolId: "plan"),
      HarnessQuotaPoolKey(kind: .codex, poolId: "gpt-5.4"),
    ]
    let unfetched = HarnessFallbackEvaluator.evaluate(
      kind: .claude, model: "claude-opus-4-6", policy: Fixture.policy(reserved: reserved))
    XCTAssertEqual(unfetched.unavailability, .reserved(poolIds: ["plan"]), "未取得でも温存を保つ")

    let codexOther = HarnessFallbackEvaluator.evaluate(
      kind: .codex, model: "gpt-5.3-codex", policy: Fixture.policy(reserved: reserved))
    XCTAssertTrue(codexOther.isUsable, "別モデル専用の温存は効かない")

    let exhaustedAndReserved = HarnessFallbackEvaluator.evaluate(
      kind: .claude, model: nil,
      policy: Fixture.policy(
        reserved: reserved,
        quotas: [Fixture.quota(.claude, pools: [Fixture.pool("plan", fiveHour: 100)])]))
    XCTAssertEqual(exhaustedAndReserved.unavailability, .reserved(poolIds: ["plan"]))
    XCTAssertTrue(exhaustedAndReserved.isThresholdReached, "各軸の事実は早期リターンせず保持する")

    let missingAdapter = HarnessFallbackEvaluator.evaluate(
      kind: .claude, model: nil, policy: Fixture.policy(reserved: reserved, available: [.codex]))
    XCTAssertEqual(
      missingAdapter.unavailability, .adapterUnavailable(.adapterNotInstalled(.claude)))

    let displayOnly = HarnessFallbackEvaluator.evaluate(
      kind: .agy, model: nil, policy: Fixture.policy(available: nil))
    XCTAssertTrue(displayOnly.isUsable, "アダプタ診断なしの文脈ではアダプタ可否を判定しない")
  }

  /// 定額枠の上限到達後は、`after-plan` かつ従量課金枠が使えるときだけ継続し、それ以外は退避する。
  func testOveragePolicyDecidesContinuationAfterPlanLimit() {
    let pools = [Fixture.pool("plan", fiveHour: 100)]
    let available = Fixture.quota(
      .claude, pools: pools, overage: Fixture.overage(.claude, availability: .available))
    let exhausted = Fixture.quota(
      .claude, pools: pools, overage: Fixture.overage(.claude, availability: .exhausted))

    let never = HarnessFallbackEvaluator.evaluate(
      kind: .claude, model: nil, policy: Fixture.policy(overage: .never, quotas: [available]))
    XCTAssertFalse(never.isUsable, "使わない方針では従量課金枠が残っていても退避する")
    XCTAssertFalse(never.usingOverage)

    let afterPlan = HarnessFallbackEvaluator.evaluate(
      kind: .claude, model: nil, policy: Fixture.policy(overage: .afterPlan, quotas: [available]))
    XCTAssertFalse(afterPlan.isUsable, "定額枠の範囲では使えない")
    XCTAssertTrue(afterPlan.canFallbackToOverage, "全候補の定額枠が使えないときだけ選べる")
    XCTAssertTrue(afterPlan.isLaunchable)
    XCTAssertTrue(afterPlan.usingOverage, "定額枠の上限後に従量課金枠で継続する")

    let drained = HarnessFallbackEvaluator.evaluate(
      kind: .claude, model: nil, policy: Fixture.policy(overage: .afterPlan, quotas: [exhausted]))
    guard case .quotaReached(_, true, _, _, true) = drained.unavailability else {
      return XCTFail("従量課金枠も使い切り: \(drained)")
    }
    XCTAssertFalse(drained.isLaunchable)

    let underLimit = HarnessFallbackEvaluator.evaluate(
      kind: .claude, model: nil,
      policy: Fixture.policy(
        overage: .afterPlan,
        quotas: [
          Fixture.quota(
            .claude, pools: [Fixture.pool("plan", fiveHour: 40)],
            overage: Fixture.overage(.claude, availability: .available))
        ]))
    XCTAssertFalse(underLimit.usingOverage, "定額枠が残っているうちは従量課金枠を使わない")
  }

  /// 実行時の従量課金枠拒否は、拒否のスコープとして記録されたプール集合を含むモデルにだけ効く。
  func testRuntimeOverageRejectionAppliesOnlyToModelsContainingScopedPools() {
    let quota = Fixture.quota(
      .claude,
      pools: [Fixture.pool("plan", fiveHour: 40), Fixture.pool("seven_day_opus", weekly: 40)],
      overage: Fixture.overage(
        .claude, availability: .exhausted, rejectedPoolIds: ["plan", "seven_day_opus"]))
    let policy = Fixture.policy(overage: .afterPlan, quotas: [quota])

    let opus = HarnessFallbackEvaluator.evaluate(
      kind: .claude, model: "claude-opus-4-6", policy: policy)
    XCTAssertTrue(opus.runtimeOverageRejected)
    guard case .quotaReached(let reached, true, _, _, true) = opus.unavailability else {
      return XCTFail("Opus は拒否のスコープに含まれる: \(opus)")
    }
    XCTAssertTrue(reached.isEmpty, "定額枠は到達していない")

    let sonnet = HarnessFallbackEvaluator.evaluate(
      kind: .claude, model: "claude-sonnet-4-6", policy: policy)
    XCTAssertFalse(sonnet.runtimeOverageRejected, "Opus 専用枠を含む拒否は Sonnet に効かない")
    XCTAssertTrue(sonnet.isUsable)

    let expired = Fixture.quota(
      .claude, pools: quota.pools,
      overage: HarnessOverageQuota(
        poolId: "extra_usage", label: nil, description: nil, availability: .exhausted,
        isUnlimited: false, meters: [],
        runtimeRejection: HarnessOverageRuntimeRejection(
          rejectedAt: Fixture.now.addingTimeInterval(-600), scopedPoolIds: ["plan"],
          expiresAt: Fixture.now.addingTimeInterval(-1))))
    XCTAssertFalse(
      HarnessFallbackEvaluator.evaluate(
        kind: .claude, model: nil, policy: Fixture.policy(quotas: [expired])
      ).runtimeOverageRejected, "失効した拒否は効かない")
  }

  /// 親の初回送信は、選択中のモデル → 全体の優先順の先頭からの最初の利用可能候補の順に決め、全候補不可はエラーにする。
  func testRootLaunchPrefersSelectionThenChainAndFailsWhenAllUnavailable() {
    let chain = [
      Fixture.candidate(.claude, "claude-opus-4-6"), Fixture.candidate(.codex, "gpt-5.4"),
    ]
    let claudeReached = Fixture.quota(.claude, pools: [Fixture.pool("plan", fiveHour: 100)])

    XCTAssertEqual(
      HarnessFallbackResolver.resolveRootLaunch(
        kind: .agy, model: "gemini-3-pro", chain: chain, policy: Fixture.policy()),
      .launch(kind: .agy, model: "gemini-3-pro", initialModelMode: .required, didFallback: false),
      "選択中が使えればそのまま")
    XCTAssertEqual(
      HarnessFallbackResolver.resolveRootLaunch(
        kind: .claude, model: nil, chain: chain, policy: Fixture.policy(quotas: [claudeReached])),
      .launch(kind: .codex, model: "gpt-5.4", initialModelMode: .required, didFallback: true),
      "選択中が上限なら全体順の最初の利用可能候補へ退避する")
    XCTAssertEqual(
      HarnessFallbackResolver.resolveRootLaunch(
        kind: .claude, model: nil, chain: [], policy: Fixture.policy(quotas: [claudeReached])),
      .launch(kind: .claude, model: nil, initialModelMode: .fallbackToCurrent, didFallback: false),
      "優先順が空ならアダプタが使える限り選択中で起動する")
    XCTAssertEqual(
      HarnessFallbackResolver.resolveRootLaunch(
        kind: .claude, model: nil, chain: [], policy: Fixture.policy(available: [.codex])),
      .adapterError(.adapterNotInstalled(.claude)))

    let allUnavailable = HarnessFallbackResolver.resolveRootLaunch(
      kind: .claude, model: nil, chain: chain,
      policy: Fixture.policy(
        reserved: [HarnessQuotaPoolKey(kind: .codex, poolId: "codex")], quotas: [claudeReached]))
    guard case .allCandidatesUnavailable(let resolution) = allUnavailable else {
      return XCTFail("全候補不可: \(allUnavailable)")
    }
    XCTAssertNil(resolution.selected)
    XCTAssertEqual(resolution.evaluations.map(\.kind), [.claude, .codex])
    XCTAssertFalse(resolution.hasAdapterProblemOnly)
  }

  /// `cli`・`model` を省略した役割あり子の起動は、役割の優先順 → 全体の優先順 → 呼び出し元の継承の順に決め、
  /// 全候補不可はエラーにする。
  func testChildLaunchResolvesRoleThenGlobalThenCaller() {
    let workspaceId = UUID()
    var state = HarnessFallbackConfigState()
    state.globalChain = [Fixture.candidate(.codex, "gpt-5.4")]
    state.globalRoleChains["reviewer"] = [Fixture.candidate(.claude, "claude-opus-4-6")]
    state.workspaceRoleChains[workspaceId] = ["planner": []]

    func launch(
      _ role: String, workspace: UUID?, policy: HarnessFallbackPolicyContext = Fixture.policy()
    )
      -> HarnessAgentLaunchResolution
    {
      let priority = state.resolveRoleFallbackPriority(for: role, workspaceId: workspace)
      return HarnessFallbackResolver.resolveAgentLaunch(
        HarnessAgentLaunchRequest(
          explicitKind: nil, explicitModel: nil, effectiveChain: priority.effectiveChain,
          roleSpecificChain: priority.isRoleSpecific ? priority.effectiveChain : [],
          callerKind: .agy, callerModel: "gemini-3-pro", lastManualModel: nil, policy: policy),
        modelOptions: { _ in [] }, didProbeModelOptions: false)
    }
    func target(
      _ kind: HarnessAgentKind, _ model: String, mode: HarnessACPInitialModelMode = .required,
      assigned: Bool = true
    ) -> HarnessAgentLaunchResolution {
      .launch(
        HarnessAgentLaunchTarget(
          kind: kind, model: model, initialModelMode: mode, assigned: assigned,
          autoFallbackDisabled: false))
    }

    XCTAssertEqual(launch("reviewer", workspace: workspaceId), target(.claude, "claude-opus-4-6"))
    XCTAssertEqual(
      launch("planner", workspace: workspaceId), target(.codex, "gpt-5.4"),
      "WS の空上書きは全体の優先順を使う")

    state.globalChain = []
    XCTAssertEqual(
      launch("planner", workspace: workspaceId),
      target(.agy, "gemini-3-pro", mode: .fallbackToCurrent, assigned: false),
      "どちらも空なら呼び出し元を継承する")

    let blocked = launch(
      "reviewer", workspace: workspaceId,
      policy: Fixture.policy(reserved: [HarnessQuotaPoolKey(kind: .claude, poolId: "plan")]))
    guard case .allFallbackCandidatesUnavailable(let resolution) = blocked else {
      return XCTFail("役割の候補がすべて使えなければ全体順へ溢れさせない: \(blocked)")
    }
    XCTAssertEqual(resolution.chain, [Fixture.candidate(.claude, "claude-opus-4-6")])
  }

  /// 全候補がアダプタ起因だけで使えないときに限り、アダプタ導入で解消し得る失敗とみなす。
  func testChainResolutionReportsAdapterOnlyFailuresAndEarliestRecovery() {
    let chain = [
      Fixture.candidate(.claude, "claude-opus-4-6"), Fixture.candidate(.codex, "gpt-5.4"),
    ]
    let adapterOnly = HarnessFallbackEvaluator.resolve(
      chain: chain, policy: Fixture.policy(available: []))
    XCTAssertTrue(adapterOnly.hasAdapterProblemOnly)

    let quotas = [
      Fixture.quota(.claude, pools: [Fixture.pool("plan", fiveHour: 100, resetsIn: 7_200)]),
      Fixture.quota(.codex, pools: [Fixture.pool("codex", fiveHour: 100, resetsIn: 1_800)]),
    ]
    let reached = HarnessFallbackEvaluator.resolve(
      chain: chain, policy: Fixture.policy(quotas: quotas))
    XCTAssertFalse(reached.hasAdapterProblemOnly)
    XCTAssertTrue(reached.hasQuotaReachedCandidate)
    XCTAssertEqual(reached.earliestRecoveryAt, Fixture.now.addingTimeInterval(1_800))
  }

}
