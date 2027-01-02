import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

final class HarnessAgentLaunchResolverTests: OrbeTestCase {
  typealias Fixture = HarnessFallbackFixtures

  let opus = Fixture.candidate(.claude, "claude-opus-4-6")
  let gpt = Fixture.candidate(.codex, "gpt-5.4")
  let gptMini = Fixture.candidate(.codex, "gpt-5.4-mini")
  let gemini = Fixture.candidate(.agy, "gemini-3-pro")
  let codexExhausted = Fixture.quota(
    .codex, pools: [Fixture.pool("codex", fiveHour: 100, resetsIn: 1_800)])

  func request(
    cli: HarnessAgentKind? = nil,
    model: String? = nil,
    effort: String? = nil,
    chain: [HarnessFallbackCandidate] = [],
    lastManualModel: String? = nil,
    policy: HarnessFallbackPolicyContext = Fixture.policy()
  ) -> HarnessAgentLaunchRequest {
    HarnessAgentLaunchRequest(
      explicitKind: cli, explicitModel: model, explicitEffort: effort, globalChain: chain,
      callerKind: .claude, callerModel: "claude-opus-4-6", lastManualModel: lastManualModel,
      policy: policy)
  }

  func resolve(
    _ request: HarnessAgentLaunchRequest,
    options: [HarnessAgentKind: [String]] = [:],
    fetchedEfforts: [String: [String]] = [:],
    probe: HarnessModelProbeResult? = nil
  ) -> HarnessAgentLaunchResolution {
    HarnessFallbackResolver.resolveAgentLaunch(
      request, modelOptions: { Fixture.cachedOptions(options[$0] ?? []) },
      effortCandidates: { _, model in
        fetchedEfforts[model].map { values in
          HarnessEffortCandidates(
            options: values.map { HarnessEffortOption(value: $0, detail: nil) },
            recommended: nil, isFetched: true)
        }
      },
      probe: probe)
  }

  func choice(
    _ effort: String, for candidate: HarnessFallbackCandidate
  ) -> HarnessEffortChoice {
    HarnessEffortChoice(
      kind: candidate.kind, model: candidate.model, effort: effort, isRequired: true)
  }

  func specified(
    _ kind: HarnessAgentKind, _ model: String?, mode: HarnessACPInitialModelMode = .required,
    effort: HarnessEffortChoice? = nil
  ) -> HarnessAgentLaunchResolution {
    .launch(
      HarnessAgentLaunchTarget(
        kind: kind, model: model, initialModelMode: mode, effort: effort, assigned: true,
        explicitlySpecified: true, fallbackFrom: nil))
  }

  func fallback(
    to candidate: HarnessFallbackCandidate, from preferred: (HarnessAgentKind, String?)? = nil,
    unusedEffort: HarnessEffortChoice? = nil
  ) -> HarnessAgentLaunchResolution {
    .launch(
      HarnessAgentLaunchTarget(
        kind: candidate.kind, model: candidate.model, initialModelMode: .required, assigned: true,
        explicitlySpecified: false,
        fallbackFrom: preferred.map {
          HarnessAgentPreferredTarget(kind: $0.0, model: $0.1, effort: unusedEffort)
        }))
  }

  func testUsableSpecifiedTargetPrecedesGlobalPriority() {
    XCTAssertEqual(
      resolve(
        request(cli: .codex, model: "gpt-5.4", chain: [gemini]),
        options: [.codex: ["gpt-5.4", "gpt-5.4-mini"]]),
      specified(.codex, "gpt-5.4"))
  }

  func testUnusableSpecifiedTargetFallsBackThroughGlobalPriority() {
    let exhausted = Fixture.policy(quotas: [codexExhausted])
    XCTAssertEqual(
      resolve(request(cli: .codex, model: "gpt-5.4", chain: [gpt, opus], policy: exhausted)),
      fallback(to: opus, from: (.codex, "gpt-5.4")))
    XCTAssertEqual(
      resolve(request(cli: .codex, chain: [gpt, gemini], policy: exhausted)),
      fallback(to: gemini, from: (.codex, "gpt-5.4")), "CLI だけの指定も同じ規則で切り替える")
    XCTAssertEqual(
      resolve(
        request(
          cli: .agy, model: "gemini-3-pro", chain: [opus],
          policy: Fixture.policy(available: [.claude]))),
      fallback(to: opus, from: (.agy, "gemini-3-pro")), "使えない CLI のモデル候補は取得しない")
    XCTAssertEqual(
      resolve(
        request(
          cli: .agy, model: "gemini-9", chain: [opus],
          policy: Fixture.policy(available: [.claude])),
        options: [.agy: ["gemini-3-pro"]]),
      fallback(to: opus, from: (.agy, "gemini-9")), "使えない CLI のモデルは候補と照合しない")
  }

  func testUnusableSpecifiedTargetWithoutPriorityReportsOnlyThatTarget() {
    let resolution = resolve(
      request(cli: .codex, model: "gpt-5.4", policy: Fixture.policy(quotas: [codexExhausted])))
    guard case .allFallbackCandidatesUnavailable(let evaluations, true, nil) = resolution else {
      return XCTFail("優先順が空なら指定の起動先だけを示す: \(resolution)")
    }
    XCTAssertEqual(evaluations.map(\.kind), [.codex])
    XCTAssertTrue(evaluations[0].isThresholdReached)
  }

  func testAllUnavailableListsSpecifiedTargetBeforeRemainingPriority() {
    let resolution = resolve(
      request(
        cli: .codex, model: "gpt-5.4", chain: [opus, gpt],
        policy: Fixture.policy(
          reserved: [HarnessQuotaPoolKey(kind: .claude, poolId: "plan")],
          quotas: [codexExhausted])))
    guard case .allFallbackCandidatesUnavailable(let evaluations, false, nil) = resolution else {
      return XCTFail("指定と優先順のすべてが使えない: \(resolution)")
    }
    XCTAssertEqual(evaluations.map(\.kind), [.codex, .claude], "指定と同じ候補は 1 回だけ示す")
  }

  func testSpecifiedTargetUsesOverageOnlyWhenNoPlanQuotaRemains() {
    let codexWithOverage = Fixture.quota(
      .codex, pools: [Fixture.pool("codex", fiveHour: 100, resetsIn: 1_800)],
      overage: Fixture.overage(.codex, availability: .available))
    let policy = Fixture.policy(overage: .afterPlan, quotas: [codexWithOverage])
    let options: [HarnessAgentKind: [String]] = [.codex: ["gpt-5.4"]]
    XCTAssertEqual(
      resolve(request(cli: .codex, model: "gpt-5.4", policy: policy), options: options),
      specified(.codex, "gpt-5.4"))
    XCTAssertEqual(
      resolve(request(cli: .codex, model: "gpt-5.4", chain: [opus], policy: policy)),
      fallback(to: opus, from: (.codex, "gpt-5.4")), "定額枠で使える候補を従量課金枠より先に選ぶ")
  }

  func testModelOutsideOptionsFailsRegardlessOfQuotaUnlessModelIsInPriority() {
    let options = ["gpt-5.4", "gpt-5.4-mini"]
    XCTAssertEqual(
      resolve(
        request(
          cli: .codex, model: "gpt-9", chain: [opus],
          policy: Fixture.policy(quotas: [codexExhausted])),
        options: [.codex: options]),
      .explicitModelInvalid(kind: .codex, requested: "gpt-9", availableModels: options),
      "利用枠の上限に達していても、モデル名の誤りは優先順へ切り替えずに拒否する")
    XCTAssertEqual(
      resolve(
        request(cli: .codex, model: "gpt-9", chain: [opus, Fixture.candidate(.codex, "gpt-9")]),
        options: [.codex: options]),
      specified(.codex, "gpt-9"), "優先順にあるモデルは候補と照合しない")
  }

  func testUncachedOptionsRequireProbeUnlessModelIsInPriority() {
    let uncached = request(cli: .agy, model: "gemini-3-pro")
    XCTAssertEqual(resolve(uncached), .needsModelProbe(kind: .agy, condition: .modelsMissing))
    XCTAssertEqual(
      resolve(
        uncached, options: [.agy: ["gemini-3-pro"]], probe: .alreadyAvailable(nil, efforts: [:])),
      specified(.agy, "gemini-3-pro"))
    XCTAssertEqual(
      resolve(request(cli: .agy, model: "gemini-3-pro", chain: [opus, gemini])),
      specified(.agy, "gemini-3-pro"), "優先順にあるモデルは取得せずに起動する")
  }

  func testFailedProbeFallsBackThroughGlobalPriority() {
    let model = "gemini-3-pro"
    let failed = HarnessModelProbeResult.failed("応答がありません。")
    XCTAssertEqual(
      resolve(request(cli: .agy, model: model), probe: failed),
      .explicitModelOptionsUnavailable(kind: .agy, requested: model))
    XCTAssertEqual(
      resolve(request(cli: .agy, model: model, chain: [opus]), probe: failed),
      fallback(to: opus, from: (.agy, model)))
    XCTAssertEqual(
      resolve(request(cli: .agy, model: model, chain: [opus]), probe: .invalidated),
      fallback(to: opus, from: (.agy, model)))

    let blocked = resolve(
      request(
        cli: .agy, model: model, chain: [gpt], policy: Fixture.policy(quotas: [codexExhausted])),
      probe: failed)
    guard
      case .allFallbackCandidatesUnavailable(let evaluations, false, let probeFailure?) = blocked
    else { return XCTFail("取得失敗と優先順の不可をまとめて示す: \(blocked)") }
    XCTAssertEqual(evaluations.map(\.kind), [.codex])
    XCTAssertEqual(probeFailure, HarnessAgentPreferredTarget(kind: .agy, model: model))
  }

  func testCLIOnlyResolvesPriorityThenLastManualThenDefault() {
    let chain = [opus, gpt, gptMini]
    XCTAssertEqual(resolve(request(cli: .codex, chain: chain)), specified(.codex, "gpt-5.4"))
    XCTAssertEqual(
      resolve(request(cli: .agy, chain: chain, lastManualModel: "gemini-3-pro")),
      specified(.agy, "gemini-3-pro", mode: .fallbackToCurrent))
    XCTAssertEqual(
      resolve(request(cli: .agy, chain: chain)), specified(.agy, nil, mode: .fallbackToCurrent))
  }

  func testModelOnlyUsesCallerCLI() {
    let options: [HarnessAgentKind: [String]] = [
      .codex: ["gpt-5.4"], .claude: ["claude-opus-4-6"], .agy: ["gemini-3-pro"],
    ]
    XCTAssertEqual(
      resolve(request(model: "claude-opus-4-6", chain: [gemini]), options: options),
      specified(.claude, "claude-opus-4-6"), "全体の優先順の先頭ではなく呼び出し元の CLI を使う")
    XCTAssertEqual(
      resolve(request(model: "gpt-5.4", chain: [gemini]), options: options),
      .explicitModelInvalid(
        kind: .claude, requested: "gpt-5.4", availableModels: ["claude-opus-4-6"]),
      "呼び出し元の CLI の選択肢に無ければ別の CLI を探さない")
  }

  func testUnspecifiedLaunchUsesGlobalPriorityThenInheritsCaller() {
    XCTAssertEqual(resolve(request(chain: [gpt, opus])), fallback(to: gpt))
    XCTAssertEqual(
      resolve(request(chain: [gpt, opus], policy: Fixture.policy(quotas: [codexExhausted]))),
      fallback(to: opus))
    XCTAssertEqual(
      resolve(request()),
      .launch(
        HarnessAgentLaunchTarget(
          kind: .claude, model: "claude-opus-4-6", initialModelMode: .fallbackToCurrent,
          assigned: false, explicitlySpecified: false, fallbackFrom: nil)),
      "優先順が空なら呼び出し元を継承する")

    let blocked = resolve(
      request(chain: [gpt], policy: Fixture.policy(quotas: [codexExhausted])))
    guard case .allFallbackCandidatesUnavailable(let evaluations, false, nil) = blocked else {
      return XCTFail("全候補が使えなければ呼び出し元を継承しない: \(blocked)")
    }
    XCTAssertEqual(evaluations.map(\.kind), [.codex])
  }

  func testExplicitModelInvalidErrorListsCandidatesUpToLimit() {
    let models = (1...35).map { "m\($0)" }
    let message = HarnessMessages.agentExplicitModelInvalidError(
      kind: .codex, requested: "x", availableModels: models)
    XCTAssertTrue(message.contains("m30 ほか 5 件"), message)
    XCTAssertFalse(message.contains("m31"), message)
    XCTAssertTrue(message.contains(#"ListModels(cli: "codex", refresh: true)"#), message)
  }

  func testEmptyPriorityChainRejectsManualRetryRequiredCallerWithExplicitReason() throws {
    let undated = try XCTUnwrap(
      HarnessQuotaWindow(usedFraction: 1, resetsAt: nil, status: .exceeded, manualRetrySerial: 5))
    let agyExhausted = Fixture.quota(
      .agy, pools: [HarnessQuotaPool(id: "gemini", label: nil, fiveHour: undated, weekly: nil)])
    let req = HarnessAgentLaunchRequest(
      explicitKind: nil, explicitModel: nil, explicitEffort: nil, globalChain: [],
      callerKind: .agy, callerModel: "gemini-pro", lastManualModel: nil,
      policy: Fixture.policy(quotas: [agyExhausted]))
    let resolution = resolve(req)
    guard case .allFallbackCandidatesUnavailable(let evaluations, true, nil) = resolution else {
      return XCTFail("空チェーンでも手動再試行必須の親を継承せず拒否するべき: \(resolution)")
    }
    XCTAssertEqual(evaluations.count, 1)
    XCTAssertTrue(evaluations[0].requiresManualRetry)
    let message = HarnessMessages.fallbackExhaustedChildError(
      evaluations: evaluations, explicitOnly: true, probeFailure: nil, now: Fixture.now)
    XCTAssertTrue(
      message.contains(L10n.string(.harnessExhaustedReasonManualRetry, .ja)), message)
  }
}
