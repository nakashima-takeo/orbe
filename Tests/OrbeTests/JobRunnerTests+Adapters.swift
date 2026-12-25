import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ACP アダプタを導入している間と、導入できないときの、`harness` のステップ。codex を、カスタムコマンドではなく、導入したアダプタで動かす。
extension JobRunnerTests {
  private typealias Support = HarnessEngineTestSupport

  private static let place = "Install or fix it in Settings > Harness > ACP Adapters."

  /// 会話を始めるステップだけでなく、始める前にモデルを確かめるステップも、導入が終わってから、導入したアダプタで動く。
  func testAnAgentStartsOnceItsAdapterIsInstalled() throws {
    let gate = AsyncGate()
    let models = StubHarnessModelProbeProvider()
    models.outcomes.set([
      .codex: .fetched(
        choice: HarnessModelChoice(
          configId: "model", currentValue: "fake-small",
          options: [HarnessACPSelectOption(value: "fake-small", name: "Small")]),
        origin: .acp)
    ])
    HarnessModelProbeProviderFactory.makeOverride = { models }
    try installCodex { _ = await gate.wait() }
    pumpMain(until: { gate.hasEntered }, "前提: 導入中")
    let runs = try [["cli": "codex"], ["cli": "codex", "model": "fake-small"]].enumerated().map {
      try register("job\($0)", steps: [Self.agent("a", "!say x", $1)])
      return try start("job\($0)")
    }
    XCTAssertTrue(holds(for: 0.3) { runs.allSatisfy { runner.runs[$0]?.status == .running } })
    XCTAssertTrue(harness.hubRegistry.activeHubs.isEmpty)
    XCTAssertNotNil(activity)

    gate.release()

    for id in runs {
      let run = try ended(id)
      XCTAssertEqual(run.status, .succeeded, run.steps["a"]?.reason ?? "")
      XCTAssertEqual(try cli(of: run, "a"), .codex)
    }
  }

  /// 導入を待つ時間も、時間の上限に数える。上限・中断・Orbe の終了は、導入の終わりを待たずに効く。新しい会話でも、前の会話を
  /// 続けるときも同じ。
  func testAnAgentWaitingForItsAdapterStopsAtOnce() throws {
    let gate = AsyncGate()
    try installCodex(isTimed: true) { _ = await gate.wait() }
    pumpMain(until: { gate.hasEntered }, "前提: 導入中")
    let agents = try agentsWaitingForCodex(["timeoutSeconds": 60])
    for (step, begin) in agents {
      let timedOut = try begin()
      try pass(60, "導入を待つ間の打ち切り")
      XCTAssertEqual(try ended(timedOut).steps[step]?.reason, "timed out after 60 s")

      let cancelled = try begin()
      _ = try reservation(after: 60, "前提: 待っている")
      try runner.cancel(cancelled)
      XCTAssertEqual(try ended(cancelled).status, .cancelled, step)
    }
    let ids = try agents.map { try $0.begin() }
    let stopped = try XCTUnwrap(runner.beginShutdown())
    Support.awaitMainVoid { await stopped.value }

    for id in ids { XCTAssertEqual(try stored(id).status, .cancelled) }
    XCTAssertFalse(harness.hubRegistry.hasAnyLiveEntries)
    XCTAssertEqual(harness.adapterCoordinator.installingKinds, [.codex], "導入は続く")
  }

  /// 導入を待つ間にフォルダが無くなると、導入できても会話を始めず、フォルダが無いことを理由に失敗する。
  func testAnAgentWhoseFolderDisappearsDuringTheInstallFails() throws {
    let folder = TestScratch.caseDir.appendingPathComponent("worktree", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    folders[Self.workspace] = folder.path
    let gate = AsyncGate()
    try installCodex { _ = await gate.wait() }
    pumpMain(until: { gate.hasEntered }, "前提: 導入中")
    let agents = try agentsWaitingForCodex()
    let ids = try agents.map { try $0.begin() }
    try FileManager.default.removeItem(at: folder)

    gate.release()

    for (id, agent) in zip(ids, agents) {
      XCTAssertEqual(
        try ended(id).steps[agent.step]?.reason,
        "the folder to run in does not exist: \(folder.path)")
    }
  }

  /// 導入に失敗すると、CLI を指定したステップは、原因と直す場所を示して失敗する。指定していなければ、優先順の次の候補で動く。
  func testAnAgentWhoseAdapterCannotBeInstalledFailsOrUsesTheNextCLI() throws {
    let gate = AsyncGate()
    try installCodex(customizing: [.claude]) {
      _ = await gate.wait()
      throw HarnessAdapterError.httpError(statusCode: 503)
    }
    pumpMain(until: { gate.hasEntered }, "前提: 導入中")
    try prioritize(.codex, .claude)
    try register("named", steps: [Self.agent("a", "!say x", ["cli": "codex"])])
    try register("any", steps: [Self.agent("a", "!say x")])
    let named = try start("named")
    let any = try start("any")
    XCTAssertTrue(holds(for: 0.3) { runner.runs[any]?.status == .running })

    gate.release()

    XCTAssertEqual(
      try ended(named).steps["a"]?.reason,
      "codex/fake-small cannot be used: ACP adapter for codex was not found."
        + " The installation failed: HTTP error response (status 503). \(Self.place)")
    let run = try ended(any)
    XCTAssertEqual(run.status, .succeeded, run.steps["a"]?.reason ?? "")
    XCTAssertEqual(try cli(of: run, "a"), .claude)
  }

  /// 導入が始まっていなければ、待たずに失敗する。公式 Registry を読めないために始まらないときは、その原因も示す。
  func testAnAgentWithoutItsAdapterFailsWithTheCause() throws {
    try Support.stageBundledOrbeMcp()
    let settings = Self.fakeHarnessSettings([])
    harness.effectiveSettingsForWorkspace = { _ in settings }
    openRunner()
    try registerUnchecked("named", steps: [Self.agent("a", "!say x", ["cli": "codex"])])
    try registerUnchecked("any", steps: [Self.agent("a", "!say x")])

    XCTAssertEqual(
      try ended(start("named")).steps["a"]?.reason,
      "codex cannot be used: ACP adapter for codex was not found. \(Self.place)")
    XCTAssertEqual(
      try ended(start("any")).steps["a"]?.reason,
      "no agent CLI can be used: No available ACP adapter was found. \(Self.place)")

    harness.adapterCoordinator.fetchRegistry()
    pumpMain(until: { harness.adapterCoordinator.registryError != nil }, "前提: 確認に失敗する")
    let reason = try XCTUnwrap(ended(start("named")).steps["a"]?.reason)
    XCTAssertTrue(
      reason.contains("was not found. The Official Registry could not be read: "), reason)
  }

  // MARK: - 準備

  /// `customizing` の CLI だけを偽の CLI にして開き、codex の導入を始める。偽の CLI を、codex のアダプタとして配る。
  private func installCodex(
    customizing kinds: [HarnessAgentKind] = [], isTimed: Bool = false,
    beforeDownload: @escaping @Sendable () async throws -> Void
  ) throws {
    try Support.stageBundledOrbeMcp()
    let transport = try HarnessAdapterTestSupport.makeRegistryTransport(
      [
        .codex: .binary(
          script: "#!/bin/sh\nexec '\(HarnessTestSupport.fakeACPPath)' --cli-style codex \"$@\"\n")
      ], beforeDownload: beforeDownload)
    HarnessAdapterHTTPTransportFactory.makeOverride = { transport }
    let settings = Self.fakeHarnessSettings(kinds)
    harness.effectiveSettingsForWorkspace = { _ in settings }
    openRunner(isTimed: isTimed)
    let coordinator = harness.adapterCoordinator
    coordinator.fetchRegistry()
    pumpMain(until: { coordinator.registrySnapshot != nil }, "前提: Registry の確認")
    coordinator.install(kind: .codex)
  }

  /// codex の導入を待つステップと、その始め方。新しい会話と、前の会話の続き。続ける会話は、先に偽の CLI で作っておく。
  private func agentsWaitingForCodex(
    _ fields: JobFields = [:]
  ) throws -> [(step: String, begin: () throws -> UUID)] {
    try register("new", steps: [Self.agent("a", "!say x", fields.merging(["cli": "codex"]) { $1 })])
    try register(
      "continued",
      steps: [
        Self.agent("a", "!say 1", ["cli": "codex"]),
        Self.agent(
          "b", "!say 2", fields.merging(["continueFrom": "a", "dependsOn": ["a"]]) { $1 }),
      ])
    let withoutCodex = harness.effectiveSettingsForWorkspace
    let settings = Self.fakeHarnessSettings()
    harness.effectiveSettingsForWorkspace = { _ in settings }
    let continued = try start("continued")
    XCTAssertEqual(try ended(continued).status, .succeeded, "前提")
    harness.effectiveSettingsForWorkspace = withoutCodex
    return [
      ("a", { try self.start("new") }),
      (
        "b",
        {
          _ = try self.runner.rerun(continued, from: ["b"])
          pumpMain(until: { self.isConnecting }, "前提: 起動コマンドを待っている")
          nextTurn()
          return continued
        }
      ),
    ]
  }

  /// 会話のプロセスの起動コマンドが決まるのを待っている。
  private var isConnecting: Bool {
    harness.hubRegistry.entries.values.contains {
      if case .starting(let hub) = $0 { hub.rootSession.process == .connecting } else { false }
    }
  }
}
