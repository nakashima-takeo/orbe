import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

final class HarnessJobLaunchResolverTests: OrbeTestCase {
  private typealias Fixture = HarnessFallbackFixtures

  private let opus = Fixture.candidate(.claude, "claude-opus-4-6")
  private let gpt = Fixture.candidate(.codex, "gpt-5.4")
  private let gptMini = Fixture.candidate(.codex, "gpt-5.4-mini")
  private let codexExhausted = Fixture.quota(
    .codex, pools: [Fixture.pool("codex", fiveHour: 100, resetsIn: 1_800)])

  private func resolve(
    cli: HarnessAgentKind? = nil,
    model: String? = nil,
    effort: String? = nil,
    chain: [HarnessFallbackCandidate] = [],
    lastManualModel: String? = nil,
    policy: HarnessFallbackPolicyContext = Fixture.policy(),
    options: [HarnessAgentKind: [String]] = [:],
    fetchedEfforts: [String]? = nil,
    probe: HarnessModelProbeResult? = nil
  ) -> HarnessJobLaunchResolution {
    HarnessFallbackResolver.resolveJobLaunch(
      HarnessJobLaunchRequest(
        explicitKind: cli, explicitModel: model, explicitEffort: effort, globalChain: chain,
        fallbackKind: .claude, fallbackModel: "claude-opus-4-6", lastManualModel: lastManualModel,
        policy: policy),
      modelOptions: { Fixture.cachedOptions(options[$0] ?? []) },
      effortCandidates: { _, _ in
        fetchedEfforts.map { values in
          HarnessEffortCandidates(
            options: values.map { HarnessEffortOption(value: $0, detail: nil) },
            recommended: nil, isFetched: true)
        }
      },
      probe: probe)
  }

  private func launch(
    _ kind: HarnessAgentKind, _ model: String?, mode: HarnessACPInitialModelMode = .required,
    autoFallbackDisabled: Bool = true
  ) -> HarnessJobLaunchResolution {
    .launch(
      HarnessJobLaunchTarget(
        kind: kind, model: model, initialModelMode: mode,
        autoFallbackDisabled: autoFallbackDisabled))
  }

  func testSpecifiedTargetAtQuotaLimitDoesNotFallBack() {
    let policy = Fixture.policy(quotas: [codexExhausted])
    for model in ["gpt-5.4", nil] {
      let resolution = resolve(
        cli: .codex, model: model, chain: [opus, gpt, gptMini], policy: policy,
        options: [.codex: ["gpt-5.4"]])
      guard case .explicitTargetUnavailable(let evaluation) = resolution else {
        return XCTFail("指定した起動先が使えなくても別の候補へ切り替えない: \(resolution)")
      }
      XCTAssertEqual(evaluation.kind, .codex)
      XCTAssertEqual(evaluation.model, "gpt-5.4")
      XCTAssertTrue(evaluation.isThresholdReached)
    }
  }

  func testUncachedOptionsRequireProbeAndFailClosedAfterProbe() {
    let model = "gemini-3-pro"
    XCTAssertEqual(
      resolve(cli: .agy, model: model), .needsModelProbe(kind: .agy, condition: .modelsMissing))
    XCTAssertEqual(
      resolve(cli: .agy, model: model, probe: .failed("応答がありません。")),
      .explicitModelOptionsUnavailable(kind: .agy, requested: model))
    XCTAssertEqual(
      resolve(
        cli: .agy, model: model, options: [.agy: [model]],
        probe: .alreadyAvailable(nil, efforts: [:])),
      launch(.agy, model))
  }

  func testEffortOutsideCandidatesIsFetchedAgainBeforeItIsRejected() throws {
    func resolve(
      _ effort: String, known: [String]?, probe: HarnessModelProbeResult? = nil
    ) -> HarnessJobLaunchResolution {
      self.resolve(
        cli: .codex, model: "gpt-5.4", effort: effort,
        policy: Fixture.policy(quotas: effort == "max" ? [codexExhausted] : []),
        options: [.codex: ["gpt-5.4"]], fetchedEfforts: known, probe: probe)
    }
    func launched(
      _ kind: HarnessAgentKind, _ model: String, effort: String
    ) -> HarnessJobLaunchResolution {
      .launch(
        HarnessJobLaunchTarget(
          kind: kind, model: model, initialModelMode: .required,
          effort: HarnessEffortChoice(kind: kind, model: model, effort: effort, isRequired: true),
          autoFallbackDisabled: true))
    }

    let low = launched(.codex, "gpt-5.4", effort: "low")
    XCTAssertEqual(resolve("low", known: ["low"]), low)
    XCTAssertEqual(resolve("low", known: nil), low, "候補が未取得なら接続後の確認に任せる")
    XCTAssertEqual(
      resolve("max", known: ["low"]), .needsModelProbe(kind: .codex, condition: .always),
      "利用枠の上限に達していても、先に effort を確かめる")
    XCTAssertEqual(
      resolve(
        "max", known: ["max"],
        probe: .fetched(
          .init(
            configId: "model", currentValue: "gpt-5.4",
            options: [.init(value: "gpt-5.4", name: "GPT")]),
          efforts: [
            "gpt-5.4": HarnessEffortCandidates(
              options: [HarnessEffortOption(value: "low", detail: nil)], recommended: nil,
              isFetched: true)
          ])),
      .explicitEffortUnavailable(
        HarnessUnavailableEffort(
          kind: .codex, model: "gpt-5.4", effort: "max", selectable: ["low"])))
    func agy(_ source: HarnessAdapterSource) -> HarnessJobLaunchResolution {
      self.resolve(
        cli: .agy, model: "gemini-3-pro", effort: "max",
        policy: Fixture.policy(sources: [.agy: source]),
        options: [.agy: ["gemini-3-pro"]], fetchedEfforts: ["low"])
    }
    let manifest = try HarnessAdapterTestSupport.seedManagedBinary(
      in: TestScratch.caseDir, seed: .init(kind: .agy))
    let probe = HarnessJobLaunchResolution.needsModelProbe(kind: .agy, condition: .always)
    XCTAssertEqual(agy(.managed(manifest)), probe)
    XCTAssertEqual(
      agy(.custom(command: "~/bin/agy acp --process-per-session", answersModelProbe: true)), probe)
    XCTAssertEqual(
      agy(.custom(command: "agy-next", answersModelProbe: false)),
      launched(.agy, "gemini-3-pro", effort: "max"))
  }

  func testSpecifiedTargetWithUnavailableAdapterFailsBeforeProbe() {
    let resolution = resolve(
      cli: .agy, model: "gemini-3-pro", effort: "max", policy: Fixture.policy(available: [.claude]),
      fetchedEfforts: ["low"])
    guard case .explicitTargetUnavailable(let evaluation) = resolution else {
      return XCTFail("アダプタ不可は取得前に失敗する: \(resolution)")
    }
    XCTAssertFalse(evaluation.isAdapterAvailable)
  }

  func testCLIOnlyResolvesPriorityThenLastManualThenDefault() {
    let chain = [opus, gpt, gptMini]
    XCTAssertEqual(resolve(cli: .codex, chain: chain), launch(.codex, "gpt-5.4"))
    XCTAssertEqual(
      resolve(cli: .agy, chain: chain, lastManualModel: "gemini-3-pro"),
      launch(.agy, "gemini-3-pro", mode: .fallbackToCurrent))
    XCTAssertEqual(resolve(cli: .agy, chain: chain), launch(.agy, nil, mode: .fallbackToCurrent))
  }

  func testSpecifiedTargetUsesOverageWhenPlanReached() {
    let codexWithOverage = Fixture.quota(
      .codex, pools: [Fixture.pool("codex", fiveHour: 100, resetsIn: 1_800)],
      overage: Fixture.overage(.codex, availability: .available))
    XCTAssertEqual(
      resolve(
        cli: .codex, model: "gpt-5.4",
        policy: Fixture.policy(overage: .afterPlan, quotas: [codexWithOverage]),
        options: [.codex: ["gpt-5.4"]]),
      launch(.codex, "gpt-5.4"))
  }

  func testUnspecifiedJobUsesGlobalPriorityAndKeepsAutoFallback() {
    XCTAssertEqual(
      resolve(chain: [gpt, opus], policy: Fixture.policy(quotas: [codexExhausted])),
      launch(.claude, "claude-opus-4-6", autoFallbackDisabled: false))
    XCTAssertEqual(
      resolve(),
      launch(
        .claude, "claude-opus-4-6", mode: .fallbackToCurrent, autoFallbackDisabled: false))
  }

  func testInvalidatedEmptyOptionsReprobesOnlyWhenEffortAndProbeSupportExist() {
    let probeable = Fixture.policy(sources: [
      .agy: .custom(command: "env A=1 agy acp", answersModelProbe: true)
    ])
    let unprobeable = Fixture.policy(sources: [
      .agy: .custom(command: "agy-next", answersModelProbe: false)
    ])
    let model = "gemini-3-pro"

    XCTAssertEqual(
      resolve(
        cli: .agy, model: model, effort: "low", policy: probeable,
        fetchedEfforts: ["low"], probe: .invalidated),
      .needsModelProbe(kind: .agy, condition: .always))
    XCTAssertEqual(
      resolve(
        cli: .agy, model: model, effort: "low", policy: unprobeable,
        fetchedEfforts: ["low"], probe: .invalidated),
      .explicitModelOptionsUnavailable(kind: .agy, requested: model))
    XCTAssertEqual(
      resolve(cli: .agy, model: model, effort: nil, policy: probeable, probe: .invalidated),
      .explicitModelOptionsUnavailable(kind: .agy, requested: model))
  }

  func testEmptyPriorityChainRejectsManualRetryRequiredFallbackBeforeLaunch() throws {
    let undated = try XCTUnwrap(
      HarnessQuotaWindow(usedFraction: 1, resetsAt: nil, status: .exceeded, manualRetrySerial: 9))
    let agyExhausted = Fixture.quota(
      .agy, pools: [HarnessQuotaPool(id: "gemini", label: nil, fiveHour: undated, weekly: nil)])
    let resolution = HarnessFallbackResolver.resolveJobLaunch(
      HarnessJobLaunchRequest(
        explicitKind: nil, explicitModel: nil, explicitEffort: nil, globalChain: [],
        fallbackKind: .agy, fallbackModel: "gemini-pro", lastManualModel: nil,
        policy: Fixture.policy(quotas: [agyExhausted])),
      modelOptions: { _ in .empty },
      effortCandidates: { _, _ in nil },
      probe: nil)
    guard case .explicitTargetUnavailable(let evaluation) = resolution else {
      return XCTFail("空チェーンでも手動再試行必須なら起動前に拒否するべき: \(resolution)")
    }
    XCTAssertEqual(evaluation.kind, .agy)
    XCTAssertEqual(evaluation.model, "gemini-pro")
    XCTAssertTrue(evaluation.requiresManualRetry)
  }
}
