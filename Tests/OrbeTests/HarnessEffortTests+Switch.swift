import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessEffortTests {
  func testManualSwitchStartsWithTheDefaultOfTheDestinationAndDropsThePendingEffort() throws {
    for destination in [Support.fake(.claude, Self.large), Support.fake(.codex, Self.large)] {
      try setDefault("medium", destination.kind, model: destination.model)
      requests.clear()
      let hub = try openConversation()
      try whileRunningTurn(in: hub) { try select("low", in: hub) }

      try switchManually(to: destination, in: hub)
      runTurn(in: hub)

      XCTAssertEqual(sentEfforts(), ["medium"], "\(destination)")
      try verifyUsesDefault(of: destination, in: hub)
    }
  }

  func testEffortSelectedForTheNextTurnModelIsSentOnlyToThatModel() throws {
    for destination in [Support.fake(.claude, Self.large), Support.fake(.codex, Self.large)] {
      try setDefault("medium", destination.kind, model: destination.model)
      let hub = try openConversation()
      let stream = try showStream(of: hub)
      stream.efforts = HarnessDefaultEffortSource(
        configStore: runtime.configStore, probeStore: runtime.modelProbeStore,
        folder: { hub.cwd },
        probeSource: { [runtime] in runtime.probeSource(for: $0, workspaceId: hub.workspaceId) })
      requests.clear()

      try whileRunningTurn(in: hub) {
        try selectForNextTurn(destination, in: hub)
        XCTAssertEqual(stream.displayedEffort, .value("medium"), "\(destination)")
        try select("low", in: hub)
        XCTAssertEqual(stream.displayedEffort, .value("low"), "\(destination)")
      }
      XCTAssertEqual(requests.sent, ["session/prompt"], "進行中のターンの CLI に送らない: \(destination)")
      runTurn(in: hub)

      XCTAssertEqual(usedEfforts(in: hub), [Self.cliSetting, "low"], "\(destination)")
      let session = hub.sessionSnapshot(id: "s1")
      XCTAssertEqual(session?.kind, destination.kind)
      XCTAssertEqual(session?.model, destination.model)
    }
  }

  func testSwitchingToAnotherCLIWithoutDefaultSendsOnlyWhatTheUserSelectsThere() throws {
    let hub = try openConversation()
    runTurn(in: hub)
    try select("low", in: hub)
    requests.clear()

    try switchManually(to: Support.fake(.codex, Self.large), in: hub)
    XCTAssertEqual(sentEfforts(), [])
    XCTAssertNil(try savedEffort(of: hub))

    try select("low", in: hub)
    restartApp()
    try setDefault("medium", .codex, model: Self.large)
    _ = try reopen(hub.conversationId)
    XCTAssertFalse(
      requests.sent.contains("session/resume"), "前提: 指示を送っていないセッションは新しく開く")
    XCTAssertEqual(sentEfforts(), ["low"])
  }

  func testAutomaticHandoffStartsWithTheDefaultOfTheDestination() throws {
    for destination in [Support.fake(.claude, Self.large), Support.fake(.codex, Self.large)] {
      try setDefault("medium", destination.kind, model: destination.model)
      requests.clear()
      let hub = try openConversation()
      HarnessFallbackWorld(chain: [Support.fake(.claude), destination]).install(on: hub)
      try select("low", in: hub)

      runTurn(in: hub, "!prompt-error-on claude/fake-small -32003 {}\n!say x")

      XCTAssertEqual(sentEfforts(), ["low", "medium"], "\(destination)")
      try verifyUsesDefault(of: destination, in: hub)
    }
  }

  func testSwitchingToAModelWithoutDefaultReturnsToTheCLISetting() throws {
    runtime.effortCatalog.recordFetched(
      [
        Self.large: HarnessEffortCandidates(
          options: [HarnessEffortOption(value: "medium", detail: nil)], recommended: "medium")
      ], for: .codex, startedAt: .now)
    struct Case {
      let kind: HarnessAgentKind
      var arguments: [String] = []
      var queries = 1
      var restored = HarnessEffortTests.cliSetting
    }
    let cases = [
      Case(kind: .claude), Case(kind: .codex),
      Case(kind: .claude, arguments: ["--cli-effort", "default"], restored: "default"),
      Case(kind: .codex, arguments: ["--cli-effort", "xhigh"], restored: "medium"),
      Case(kind: .agy, queries: 0),
    ]
    for item in cases {
      let hub = try openConversation(item.kind, launcher: launcher(item.arguments))
      runTurn(in: hub)
      try select("low", in: hub)
      requests.clear()

      try switchModel(to: Self.large, in: hub)

      let queries = requests.all.filter { $0["method"]?.stringValue == "session/options" }
      XCTAssertEqual(
        queries.map { $0["params"]?["cwd"]?.stringValue },
        Array(repeating: hub.cwd, count: item.queries), "\(item)")
      XCTAssertEqual(sentEfforts(), [item.restored], "\(item)")
      XCTAssertEqual(try savedEffort(of: hub), item.restored, "\(item)")
      if item.kind == .claude {
        let options = queries.first?["params"]?["_meta"]?["claudeCode"]?["options"]
        XCTAssertEqual(options?["model"]?.stringValue, Self.large, "切替先のモデルの設定を問い合わせる")
      }
    }
  }

  func testSwitchingKeepsTheReportedEffortUnlessTheRecommendationIsFetchedAndSelectable() throws {
    let cases = [
      (name: "取得済みの印が無い候補", recommended: "medium", isFetched: false),
      (name: "接続の選択肢に無い値", recommended: "ultra", isFetched: true),
    ]
    for item in cases {
      runtime.effortCatalog.recordFetched(
        [
          Self.large: HarnessEffortCandidates(
            options: [HarnessEffortOption(value: item.recommended, detail: nil)],
            recommended: item.recommended)
        ], for: .codex, startedAt: .now)
      if !item.isFetched { runtime.effortCatalog.markUnfetched(for: .codex) }
      let hub = try openConversation(.codex, launcher: launcher(["--cli-effort", "xhigh"]))
      runTurn(in: hub)
      try select("low", in: hub)
      requests.clear()

      try switchModel(to: Self.large, in: hub)

      XCTAssertTrue(requests.sent.contains("session/options"), item.name)
      XCTAssertEqual(sentEfforts(), [], item.name)
      XCTAssertEqual(try savedEffort(of: hub), "low", item.name)
    }
  }

  func testConnectedModelSwitchKeepsRecommendedEffortAfterCustomCommandGenerationAdvances() throws {
    let custom = "'\(HarnessTestSupport.fakeACPPath)' --cli-style codex"
    var layer = SettingsLayer()
    layer[SettingKeys.harnessAdapterCommandCodex] = custom
    runtime.effectiveSettingsForWorkspace = { _ in EffectiveSettings(layer) }
    let command = HarnessAdapterCommand(
      executable: HarnessTestSupport.fakeACPPath,
      arguments: ["--cli-style", "codex"] + requests.launchArguments
        + ["--efforts-json", Self.bothModels, "--cli-effort", "xhigh"],
      customAdapterCommand: custom)
    let hub = try openConversation(.codex, launcher: { _ in command })
    let source = runtime.probeSource(for: .codex, workspaceId: nil, customAdapterCommand: custom)
    runtime.effortCatalog.recordFetched(
      [
        Self.large: HarnessEffortCandidates(
          options: [HarnessEffortOption(value: "medium", detail: nil)], recommended: "medium")
      ], for: .codex, startedAt: .now, source: source)
    runtime.invalidateAdapterConfiguration(for: .codex, scope: .installation)
    runTurn(in: hub)
    try select("low", in: hub)
    requests.clear()

    try switchModel(to: Self.large, in: hub)

    XCTAssertEqual(sentEfforts(), ["medium"])
    XCTAssertEqual(try savedEffort(of: hub), "medium")
  }

  func testInterruptingTheCLISettingQueryKeepsTheReportedEffortAndCompletesTheSwitch() throws {
    let hub = try openConversation(launcher: launcher(["--options-hang"]))
    runTurn(in: hub)
    try select("xhigh", in: hub)
    var result: HarnessSetModelResult?
    Task { @MainActor in result = await hub.setModel(Self.large, origin: .manual) }
    pumpMain(until: { hub.hasRunningTurn }, timeout: Support.timeout, "中断できる状態")
    guard case .rejected = try Support.awaitMain({ await hub.setEffort("low") }) else {
      return XCTFail("モデルの切替中は effort の変更を拒否する")
    }

    _ = hub.interrupt()
    pumpMain(until: { result != nil }, timeout: Support.timeout)

    XCTAssertEqual(result, .switched(Self.large))
    XCTAssertFalse(hub.hasRunningTurn)
    XCTAssertEqual(sentEfforts(), ["xhigh"])
    runTurn(in: hub)
    XCTAssertEqual(usedEfforts(in: hub).last, "medium", "CLI が切替先のモデルに選んだ値で続ける")
    XCTAssertEqual(try savedEffort(of: hub), "medium")
  }

  func testSwitchAnnouncedBeforeItsResponseConfirmsTheModelAndTheEffortTogether() throws {
    let hub = try openConversation(
      .codex, launcher: launcher(["--announce-model-switch", "--options-hang"]))
    runTurn(in: hub)
    try select("xhigh", in: hub)
    var result: HarnessSetModelResult?
    Task { @MainActor in result = await hub.setModel(Self.large, origin: .manual) }
    pumpMain(
      until: { hub.hasRunningTurn && self.requests.sent.contains("session/options") },
      timeout: Support.timeout, "中断できる状態")

    XCTAssertEqual(hub.sessionSnapshot(id: "s1")?.model, Self.small)
    XCTAssertEqual(try savedModelAndEffort(of: hub), [Self.small, "xhigh"])

    _ = hub.interrupt()
    pumpMain(until: { result != nil }, timeout: Support.timeout)
    XCTAssertEqual(result, .switched(Self.large))
    XCTAssertEqual(hub.sessionSnapshot(id: "s1")?.model, Self.large)
    XCTAssertEqual(try savedModelAndEffort(of: hub), [Self.large, "medium"])
  }

  func testFailedSwitchFollowsTheModelAndTheEffortTheCLIReports() throws {
    for (selected, reported) in [(nil, Self.cliSetting), ("xhigh", "medium")] {
      let hub = try openConversation(
        .codex,
        launcher: launcher(["--announce-model-switch", "--reject-model-after-switch", Self.large]))
      runTurn(in: hub)
      if let selected { try select(selected, in: hub) }

      let result = try Support.awaitMain { await hub.setModel(Self.large, origin: .manual) }
      guard case .rejected = result else { return XCTFail("CLI の失敗は理由を返す") }

      let session = hub.sessionSnapshot(id: "s1")
      XCTAssertEqual([session?.model, session?.effort], [Self.large, reported])
      XCTAssertEqual(
        try savedModelAndEffort(of: hub), [Self.large, selected == nil ? nil : reported])
      runTurn(in: hub)
      XCTAssertEqual(usedEfforts(in: hub).last, reported)
    }
  }

  func testConfirmingTheCurrentModelReturnsToItsDefaultWithoutRecordingASwitch() throws {
    try setDefault("medium")
    let hub = try openConversation()
    try whileRunningTurn(in: hub) { try select("low", in: hub) }

    XCTAssertEqual(try Support.awaitMain { await hub.restoreDefaultEffort() }, .changed)
    XCTAssertEqual(try savedEffort(of: hub), "medium")
    XCTAssertEqual(sentEfforts(), ["medium"], "使用中の値が既定と同じなら送り直さない")

    try select("low", in: hub)
    XCTAssertEqual(try Support.awaitMain { await hub.restoreDefaultEffort() }, .changed)
    runTurn(in: hub)
    XCTAssertEqual(usedEfforts(in: hub).last, "medium")

    try setDefault(nil)
    XCTAssertEqual(try Support.awaitMain { await hub.restoreDefaultEffort() }, .changed)
    runTurn(in: hub)
    XCTAssertEqual(usedEfforts(in: hub).last, Self.cliSetting, "既定が未設定なら CLI の設定へ戻す")
    XCTAssertEqual(try savedEffort(of: hub), Self.cliSetting)
    XCTAssertFalse(
      hub.entries(forSession: "s1").contains { if case .model = $0 { true } else { false } })
  }

  private func verifyUsesDefault(
    of destination: HarnessFallbackCandidate, in hub: HarnessHub
  ) throws {
    let session = hub.sessionSnapshot(id: "s1")
    XCTAssertEqual(session?.kind, destination.kind)
    XCTAssertEqual(session?.model, destination.model)
    XCTAssertEqual(usedEfforts(in: hub).last, "medium", "\(destination)")
    XCTAssertEqual(try savedEffort(of: hub), "medium", "\(destination)")
  }

  private func selectForNextTurn(
    _ destination: HarnessFallbackCandidate, in hub: HarnessHub
  ) throws {
    guard destination.kind != .claude else {
      return XCTAssertEqual(
        try Support.awaitMain { await hub.setModel(destination.model, origin: .manual) },
        .appliesNextTurn)
    }
    XCTAssertEqual(
      try Support.awaitMain {
        await hub.handoffRoot(
          to: destination.kind, model: .explicit(destination.model), origin: .manual)
      }, .appliesNextTurn)
  }

  private func switchManually(to destination: HarnessFallbackCandidate, in hub: HarnessHub) throws {
    guard destination.kind != .claude else {
      return try switchModel(to: destination.model, in: hub)
    }
    XCTAssertEqual(
      try Support.awaitMain {
        await hub.handoffRoot(
          to: destination.kind, model: .explicit(destination.model), origin: .manual)
      }, .switched(kind: destination.kind, model: destination.model))
  }
}
