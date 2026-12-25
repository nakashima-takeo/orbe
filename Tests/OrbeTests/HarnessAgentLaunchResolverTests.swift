import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

final class HarnessAgentLaunchResolverTests: OrbeTestCase {
  private typealias Fixture = HarnessFallbackFixtures

  private func request(
    cli: HarnessAgentKind? = nil,
    model: String? = nil,
    chain: [HarnessFallbackCandidate] = [],
    roleChain: [HarnessFallbackCandidate] = [],
    lastManualModel: String? = nil,
    policy: HarnessFallbackPolicyContext? = Fixture.policy()
  ) -> HarnessAgentLaunchRequest {
    HarnessAgentLaunchRequest(
      explicitKind: cli, explicitModel: model, effectiveChain: chain,
      roleSpecificChain: roleChain, callerKind: .claude, callerModel: "claude-opus-4-6",
      lastManualModel: lastManualModel, policy: policy)
  }

  private func resolve(
    _ request: HarnessAgentLaunchRequest,
    options: [HarnessAgentKind: [String]] = [:],
    didProbe: Bool = false
  ) -> HarnessAgentLaunchResolution {
    HarnessFallbackResolver.resolveAgentLaunch(
      request, modelOptions: { options[$0] ?? [] }, didProbeModelOptions: didProbe)
  }

  private func explicit(
    _ kind: HarnessAgentKind, _ model: String?, mode: HarnessACPInitialModelMode = .required
  ) -> HarnessAgentLaunchResolution {
    .launch(
      HarnessAgentLaunchTarget(
        kind: kind, model: model, initialModelMode: mode, assigned: true,
        autoFallbackDisabled: true))
  }

  private let codexExhausted = Fixture.quota(
    .codex, pools: [Fixture.pool("codex", fiveHour: 100, resetsIn: 1_800)])

  func testExplicitCLIAndModelLaunchesOnlyThatTarget() {
    let chain = [Fixture.candidate(.agy, "gemini-3-pro")]
    XCTAssertEqual(
      resolve(
        request(cli: .codex, model: "gpt-5.4", chain: chain),
        options: [.codex: ["gpt-5.4", "gpt-5.4-mini"]]),
      explicit(.codex, "gpt-5.4"))
  }

  func testExplicitModelOutsideOptionsFailsWithAvailableModels() {
    let options = ["gpt-5.4", "gpt-5.4-mini"]
    XCTAssertEqual(
      resolve(request(cli: .codex, model: "gpt-9"), options: [.codex: options]),
      .explicitModelInvalid(kind: .codex, requested: "gpt-9", availableModels: options))
  }

  func testUncachedOptionsRequireProbeAndFailClosedAfterProbe() {
    let explicitRequest = request(cli: .agy, model: "gemini-3-pro")
    XCTAssertEqual(resolve(explicitRequest), .needsModelProbe(kind: .agy))
    XCTAssertEqual(
      resolve(explicitRequest, didProbe: true),
      .explicitModelOptionsUnavailable(kind: .agy, requested: "gemini-3-pro"))
    XCTAssertEqual(
      resolve(explicitRequest, options: [.agy: ["gemini-3-pro"]], didProbe: true),
      explicit(.agy, "gemini-3-pro"))
  }

  func testExplicitTargetWithUnavailableAdapterFailsBeforeProbe() {
    let resolution = resolve(
      request(cli: .agy, model: "gemini-3-pro", policy: Fixture.policy(available: [.claude])))
    guard case .explicitTargetUnavailable(let evaluation) = resolution else {
      return XCTFail("アダプタ不可は取得前に失敗する: \(resolution)")
    }
    XCTAssertFalse(evaluation.isAdapterAvailable)
  }

  func testExplicitTargetAtQuotaLimitDoesNotFallBack() {
    let chain = [Fixture.candidate(.claude, "claude-opus-4-6")]
    let resolution = resolve(
      request(
        cli: .codex, model: "gpt-5.4", chain: chain,
        policy: Fixture.policy(quotas: [codexExhausted])),
      options: [.codex: ["gpt-5.4"]])
    guard case .explicitTargetUnavailable(let evaluation) = resolution else {
      return XCTFail("明示指定は利用枠不足でも別候補へ逃げない: \(resolution)")
    }
    XCTAssertEqual(evaluation.kind, .codex)
    XCTAssertTrue(evaluation.isThresholdReached)
  }

  func testCLIOnlyResolvesChainThenLastManualThenDefault() {
    let chain = [
      Fixture.candidate(.claude, "claude-opus-4-6"), Fixture.candidate(.codex, "gpt-5.4"),
      Fixture.candidate(.codex, "gpt-5.4-mini"),
    ]
    XCTAssertEqual(resolve(request(cli: .codex, chain: chain)), explicit(.codex, "gpt-5.4"))
    XCTAssertEqual(
      resolve(request(cli: .agy, chain: chain, lastManualModel: "gemini-3-pro")),
      explicit(.agy, "gemini-3-pro", mode: .fallbackToCurrent))
    XCTAssertEqual(
      resolve(request(cli: .agy, chain: chain)), explicit(.agy, nil, mode: .fallbackToCurrent))
  }

  func testCLIOnlyDoesNotFallBackWithinSameCLI() {
    let chain = [Fixture.candidate(.codex, "gpt-5.4"), Fixture.candidate(.codex, "gpt-5.4-mini")]
    let resolution = resolve(
      request(cli: .codex, chain: chain, policy: Fixture.policy(quotas: [codexExhausted])))
    guard case .explicitTargetUnavailable(let evaluation) = resolution else {
      return XCTFail("同じ CLI の別モデルへ逃げない: \(resolution)")
    }
    XCTAssertEqual(evaluation.model, "gpt-5.4")
  }

  func testModelOnlyUsesRoleSpecificHeadOrCallerCLI() {
    let globalChain = [Fixture.candidate(.agy, "gemini-3-pro")]
    let roleChain = [Fixture.candidate(.codex, "gpt-5.4-mini")]
    let options: [HarnessAgentKind: [String]] = [
      .codex: ["gpt-5.4"], .claude: ["claude-opus-4-6"], .agy: ["gemini-3-pro"],
    ]
    XCTAssertEqual(
      resolve(
        request(model: "gpt-5.4", chain: roleChain, roleChain: roleChain), options: options),
      explicit(.codex, "gpt-5.4"))
    XCTAssertEqual(
      resolve(request(model: "claude-opus-4-6", chain: globalChain), options: options),
      explicit(.claude, "claude-opus-4-6"),
      "全体の優先順の先頭ではなく呼び出し元の CLI を使う")
    XCTAssertEqual(
      resolve(request(model: "gpt-5.4", chain: globalChain), options: options),
      .explicitModelInvalid(
        kind: .claude, requested: "gpt-5.4", availableModels: ["claude-opus-4-6"]),
      "呼び出し元の CLI の選択肢に無ければ別の CLI を探さない")
  }

  func testExplicitTargetUsesOverageWhenPlanReached() {
    let codexWithOverage = Fixture.quota(
      .codex, pools: [Fixture.pool("codex", fiveHour: 100, resetsIn: 1_800)],
      overage: Fixture.overage(.codex, availability: .available))
    XCTAssertEqual(
      resolve(
        request(
          cli: .codex, model: "gpt-5.4",
          policy: Fixture.policy(overage: .afterPlan, quotas: [codexWithOverage])),
        options: [.codex: ["gpt-5.4"]]),
      explicit(.codex, "gpt-5.4"))
  }

  func testExplicitTargetWithoutPolicySkipsQuotaEvaluation() {
    XCTAssertEqual(
      resolve(
        request(cli: .codex, model: "gpt-5.4", policy: nil), options: [.codex: ["gpt-5.4"]]),
      explicit(.codex, "gpt-5.4"))
  }

  func testExplicitModelInvalidErrorListsCandidatesUpToLimit() {
    let models = (1...35).map { "m\($0)" }
    let message = HarnessMessages.agentExplicitModelInvalidError(
      kind: .codex, requested: "x", availableModels: models)
    XCTAssertTrue(message.contains("m30 ほか 5 件"), message)
    XCTAssertFalse(message.contains("m31"), message)
    XCTAssertTrue(message.contains(#"ListModels(cli: "codex", refresh: true)"#), message)
  }
}
