import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 利用枠が尽きたときの、`harness` のステップ。
extension JobRunnerTests {
  private typealias Support = HarnessEngineTestSupport

  private func setQuota(_ kind: HarnessAgentKind, usedPercent: Int) {
    let pool = HarnessFallbackFixtures.pool(
      kind == .codex ? HarnessQuotaPool.codexBasePoolId : "plan", fiveHour: usedPercent,
      resetsIn: nil)
    let usage = harness.usageStore
    usage.store(
      usage.quota(for: kind), state: .loaded, pools: [pool], updatedAt: Date(), overage: nil)
  }

  func prioritize(_ kinds: HarnessAgentKind...) throws {
    try harness.configStore.setGlobalFallbackPriority(
      kinds.map { Support.fake($0) }, scope: .global)
  }

  /// 会話を今動かしている CLI。
  func cli(of run: JobRun, _ step: String) throws -> HarnessAgentKind {
    let conversation = try XCTUnwrap(run.result(step)?.conversation)
    return try harness.conversationStore.loadConversation(id: conversation.uuidString)
      .sessions[0].kind
  }

  /// 始める前にすべての候補の枠が尽きていれば、回復してから始める。CLI やモデルを指定したステップは、待たずに失敗する。
  func testAnAgentStepStartsOnceTheQuotaRecoversUnlessItNamesItsCLI() throws {
    try Support.stageBundledOrbeMcp()
    openRunner()
    try prioritize(.codex, .claude)
    for kind in [HarnessAgentKind.codex, .claude] { setQuota(kind, usedPercent: 100) }
    try register("any", steps: [Self.agent("a", "!say 回復後")])
    harness.hubRegistry.commitModelCache(
      kind: .codex,
      choice: HarnessModelChoice(
        configId: "model", currentValue: "fake-small",
        options: [HarnessACPSelectOption(value: "fake-small", name: "Small")]),
      origin: .acp)

    let named: [JobFields] = [["cli": "codex"], ["cli": "codex", "model": "fake-small"]]
    for (index, fields) in named.enumerated() {
      try register("named\(index)", steps: [Self.agent("a", "!say x", fields)])
      let run = try ended(start("named\(index)"))
      XCTAssertEqual(run.status, .failed, "\(fields)")
      let reason = run.steps["a"]?.reason ?? ""
      XCTAssertEqual(
        reason, "codex/fake-small cannot be used: the 5h quota is used up", "\(fields)")
    }

    let id = try start("any")
    let hub = try conversation()
    pumpMain(until: { hub.rootSession.recoveryWait != nil }, timeout: 20, "枠の回復を待たない")
    XCTAssertEqual(runner.runs[id]?.status, .running)
    XCTAssertEqual(runner.quotaWaits(of: id), ["a": "waiting for quota to recover"])
    pumpMain(until: { activity == nil }, "枠の回復を待つ間も、Orbe が電力を使い続ける")

    setQuota(.codex, usedPercent: 10)
    XCTAssertEqual(try ended(id).result("a")?.output, "回復後")
    XCTAssertEqual(runner.quotaWaits(of: id), [:])
  }

  /// 途中で枠が尽きると、次の候補が続ける。CLI を指定したステップと、その会話を続けるステップは、別の CLI へ移らずに失敗する。
  func testAnotherCLITakesOverAnExhaustedAgentUnlessTheStepNamesItsCLI() throws {
    try Support.stageBundledOrbeMcp()
    openRunner()
    try prioritize(.claude, .codex)
    let prompt = "!prompt-error-on claude/fake-small -32003 {}\n!say 続き"
    // 引き継ぐ途中を確認待ちと取り違えると、`fail` で失敗する。
    try register("any", steps: [Self.agent("a", prompt, ["interactionPolicy": "fail"])])
    try register("named", steps: [Self.agent("a", prompt, ["cli": "claude"])])
    try register(
      "continued",
      steps: [
        Self.agent("a", "!say 1", ["cli": "claude"]),
        Self.agent("b", "!say 2", ["continueFrom": "a", "dependsOn": ["a"]]),
      ])

    let any = try ended(start("any"))
    XCTAssertEqual(any.result("a")?.output, "続き")
    XCTAssertEqual(try cli(of: any, "a"), .codex)

    let named = try ended(start("named"))
    XCTAssertEqual(named.status, .failed)
    XCTAssertEqual(try cli(of: named, "a"), .claude)

    let id = try start("continued")
    XCTAssertEqual(try ended(id).status, .succeeded)
    setQuota(.claude, usedPercent: 100)
    _ = try runner.rerun(id, from: ["b"])
    let continued = try ended(id)
    XCTAssertEqual(continued.steps["b"]?.status, .failed)
    XCTAssertEqual(
      continued.steps["b"]?.reason, "claude/fake-small cannot be used: the 5h quota is used up")
    XCTAssertEqual(try cli(of: continued, "b"), .claude)
  }
}
