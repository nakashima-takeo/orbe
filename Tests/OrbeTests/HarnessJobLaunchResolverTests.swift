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
    chain: [HarnessFallbackCandidate] = [],
    lastManualModel: String? = nil,
    policy: HarnessFallbackPolicyContext = Fixture.policy(),
    options: [HarnessAgentKind: [String]] = [:],
    didProbe: Bool = false
  ) -> HarnessJobLaunchResolution {
    HarnessFallbackResolver.resolveJobLaunch(
      HarnessJobLaunchRequest(
        explicitKind: cli, explicitModel: model, globalChain: chain, fallbackKind: .claude,
        fallbackModel: "claude-opus-4-6", lastManualModel: lastManualModel, policy: policy),
      modelOptions: { options[$0] ?? [] }, didProbeModelOptions: didProbe)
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
    XCTAssertEqual(resolve(cli: .agy, model: model), .needsModelProbe(kind: .agy))
    XCTAssertEqual(
      resolve(cli: .agy, model: model, didProbe: true),
      .explicitModelOptionsUnavailable(kind: .agy, requested: model))
    XCTAssertEqual(
      resolve(cli: .agy, model: model, options: [.agy: [model]], didProbe: true),
      launch(.agy, model))
  }

  func testSpecifiedTargetWithUnavailableAdapterFailsBeforeProbe() {
    let resolution = resolve(
      cli: .agy, model: "gemini-3-pro", policy: Fixture.policy(available: [.claude]))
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
}
