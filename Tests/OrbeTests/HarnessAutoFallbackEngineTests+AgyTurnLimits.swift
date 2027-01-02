import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAutoFallbackEngineTests {
  func unprobeable(_ log: HarnessPromptLog, extra: [String] = []) -> String {
    let args =
      ["--cli-style", "agy", "--add-model", "claude-sonnet-4"] + extra + log.launchArguments
    return ([HarnessTestSupport.fakeACPPath] + args).map(ShellWord.quoted).joined(separator: " ")
  }

  private func childFailures(_ hub: HarnessHub) -> Int {
    Support.deliveredItems(in: hub, sessionId: "s1").flatMap { $0 }
      .filter { $0.kind == .childFailed }.count
  }

  func testUnprobeableInitialAndPushedLimitsStopChildAndAllowExplicitRetry() throws {
    let status =
      #"{"pools":[{"poolId":"gemini","state":"exhausted","meters":["#
      + #"{"meterId":"primary","usedPercent":100,"window":"PT5H"}]}]}"#
    for initial in [true, false] {
      let log = HarnessPromptLog(name: "status-\(initial)")
      let extra =
        ["--add-model", "gemini-pro"]
        + (initial ? ["--initial-quota", "--quota-json", status] : [])
      let runtime = try runtimeForLimit(unprobeable(log, extra: extra))
      defer {
        Support.shutdownAll(runtime.hubRegistry)
        runtime.finalizeForTermination()
      }
      try runtime.configStore.setGlobalFallbackPriority([Support.fake(.agy, "gemini-pro")])
      let commands = HarnessAgyConversationCommands()
      let workspace = UUID()
      let parent = try commands.open(in: runtime, workspace: workspace, kind: .codex)
      let world = HarnessFallbackWorld(chain: [Support.fake(.agy, "gemini-pro")])
      world.installTimer(on: parent)
      let prompt = initial ? "!say 依頼" : "!quota-push " + status
      parent.submitHuman(try Support.toolLine("Agent", ["cli": "agy", "prompt": prompt]))
      if !initial {
        Support.waitForOutcomes(in: parent, atLeast: 2)
        pumpMain(until: { Probe.entries(parent, "s2").contains(.released(exited: false)) })
        parent.submitHuman(try Support.toolLine("Agent", ["resume": "s2", "prompt": "!say 再開"]))
      }
      pumpMain(
        until: { self.childFailures(parent) == 1 || world.pendingTimers.count == 1 },
        "子の上限判定")
      XCTAssertEqual(childFailures(parent), 1)
      XCTAssertEqual(world.pendingTimers.count, 0)
      XCTAssertEqual(log.models.count, initial ? 0 : 1)
      let root = try commands.open(in: runtime, workspace: workspace, model: "gemini-pro")
      world.installTimer(on: root)
      root.submitHuman("!say 初回")
      pumpMain(until: { root.rootExhaustedStopBanner != nil || world.pendingTimers.count == 1 })
      root.dismissRootExhaustedStopBanner()
      root.submitHuman("!say 明示入力")
      Support.waitForOutcomes(in: root, atLeast: 1)
      root.submitHuman("!say 続行")
      Support.waitForOutcomes(in: root, atLeast: 2)
      XCTAssertEqual(Array(log.texts.suffix(2)), ["!say 明示入力", "!say 続行"])
    }
  }

  func testUnidentifiedChildLimitSurvivesRecoveryAndFailureOfAnotherModel() throws {
    let log = HarnessPromptLog()
    let runtime = try runtimeForLimit(unprobeable(log))
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let chain = [Support.fake(.agy), Support.fake(.agy, "claude-sonnet-4")]
    try runtime.configStore.setGlobalFallbackPriority(chain)
    let world = HarnessFallbackWorld(chain: chain)
    runtime.usageStore.now = { world.now }
    let workspace = UUID()
    let parent = try HarnessAgyConversationCommands().open(
      in: runtime, workspace: workspace, kind: .codex)
    world.installTimer(on: parent)
    let adapter = try runtime.adapterResolver.resolveCommand(
      for: .agy, settings: runtime.effectiveSettingsForWorkspace(workspace)
    ).inDirectory(parent.cwd)
    runtime.usageStore.handleSignal(
      .quotaExceeded(
        kind: .agy, model: "claude-sonnet-4", sessionModelHints: nil,
        detail: .init(
          poolId: "3p", meterId: nil, resetsAt: world.now + 60, rateLimit: nil, source: .acpError),
        agyAdapterCommand: adapter))
    let request = """
      !prompt-error-on agy/fake-small -32003 {}
      !prompt-error-on agy/claude-sonnet-4 -32003 {"poolId":"3p"}
      """
    parent.submitHuman(try Support.toolLine("Agent", ["cli": "agy", "prompt": request]))
    pumpMain(until: { world.pendingTimers.count == 1 }, "他社枠の回復待ち")
    XCTAssertEqual(log.models, ["fake-small"])
    world.now += 65
    world.fireLatestTimer()
    pumpMain(
      until: {
        self.childFailures(parent) == 1 || world.timers.count == 2 || log.models.count == 3
      },
      "切替先の上限判定")
    XCTAssertEqual(log.models, ["fake-small", "claude-sonnet-4"])
    XCTAssertEqual(childFailures(parent), 1)
    XCTAssertEqual(world.pendingTimers.count, 0)
  }

  func testUnidentifiedAgyLimitRequiresAConfirmedRecoveryAfterFailedQuery() throws {
    for unavailable in [false, true] {
      let log = HarnessPromptLog(name: "query-\(unavailable)")
      let command =
        HarnessAgyConversationCommands().first + " "
        + log.launchArguments.map(ShellWord.quoted).joined(separator: " ")
      let provider = StubHarnessUsageProvider()
      let runtime = try runtimeForLimit(command, provider: provider)
      defer {
        Support.shutdownAll(runtime.hubRegistry)
        runtime.finalizeForTermination()
      }
      let hub = try HarnessAgyConversationCommands().open(in: runtime, workspace: UUID())
      let world = HarnessFallbackWorld(chain: [Support.fake(.agy)])
      world.installTimer(on: hub)
      let available = HarnessUsageFetchOutcome.loaded(
        pools: [HarnessFallbackFixtures.pool("gemini", fiveHour: 10, resetsIn: nil)], overage: nil)
      provider.outcomes.set([.agy: available])
      Support.awaitMainVoid {
        await runtime.usageStore.refresh(kinds: [.agy], customAdapterCommands: [.agy: command])
          .value
      }
      provider.outcomes.set([.agy: .failed])
      hub.submitHuman("!say 途中の回答\n!prompt-error -32003 {}")
      pumpMain(until: { world.pendingTimers.count == 1 })
      world.fireLatestTimer()
      pumpMain(until: { world.timers.count == 2 || log.models.count == 2 }, "使用量の再確認")
      XCTAssertEqual(log.models, ["fake-small"])
      guard world.pendingTimers.count == 1 else { return XCTFail("再確認の予約") }
      provider.outcomes.set([.agy: unavailable ? .unavailable : available])
      world.fireLatestTimer()
      Support.waitForOutcomes(in: hub, atLeast: 1)
      XCTAssertEqual(log.models, ["fake-small", "fake-small"])
    }
  }

  func testUnidentifiedAgyLimitRespectsItsOwnResetWhenCodexRecoversEarlier() throws {
    let log = HarnessPromptLog()
    let runtime = try runtimeForLimit(unprobeable(log))
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let chain = [Support.fake(.agy), Support.fake(.codex)]
    try runtime.configStore.setGlobalFallbackPriority(chain)
    let hub = try HarnessAgyConversationCommands().open(in: runtime, workspace: UUID())
    let world = HarnessFallbackWorld(chain: chain)
    world.installTimer(on: hub)
    runtime.usageStore.now = { world.now }
    runtime.usageStore.handleSignal(
      .quotaExceeded(
        kind: .codex, model: "fake-small", sessionModelHints: nil,
        detail: .init(
          poolId: "codex", meterId: "primary", resetsAt: world.now + 60, rateLimit: nil,
          source: .acpError)))
    let reset = ISO8601DateFormatter().string(from: world.now + 600)
    hub.submitHuman("!say 作業中\n!prompt-error-on agy/fake-small -32003 {\"resetsAt\":\"\(reset)\"}")
    pumpMain(until: { world.pendingTimers.count == 1 }, "上限到達後の回復待ち")
    XCTAssertEqual(world.pendingTimers.first?.fireAt, world.now + 65)
    world.now += 65
    world.fireLatestTimer()
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertEqual(log.models, ["fake-small"])
    XCTAssertEqual(Probe.handoffs(hub).map(\.toKind), [.codex])
  }
}

extension HarnessAutoFallbackEngineTests {
  func testDismissedStopAllowsRetryButGeneralFailureUsesAnotherCandidate() throws {
    for stopped in [true, false] {
      let log = HarnessPromptLog(name: "stopped-\(stopped)")
      let runtime = try runtimeForLimit(unprobeable(log, extra: ["--add-model", "gemini-pro"]))
      defer {
        Support.shutdownAll(runtime.hubRegistry)
        runtime.finalizeForTermination()
      }
      try runtime.configStore.setGlobalFallbackPriority([Support.fake(.agy, "gemini-pro")])
      let workspace = UUID()
      let commands = HarnessAgyConversationCommands()
      let hub = try commands.open(in: runtime, workspace: workspace, model: "gemini-pro")
      let other = try commands.open(in: runtime, workspace: workspace, model: "gemini-pro")
      hub.submitHuman(stopped ? "!say 初回" : "!prompt-error -32603 {}")
      Support.waitForOutcomes(in: hub, atLeast: 1)
      other.submitHuman(#"!prompt-error -32003 {"poolId":"gemini"}"#)
      Support.waitForOutcomes(in: other, atLeast: 1)
      if stopped {
        hub.submitHuman("!say 未送信")
        pumpMain(until: { hub.rootExhaustedStopBanner != nil }, "入力の未送信による停止")
        let body = HarnessTabBody(
          conversationId: try XCTUnwrap(UUID(uuidString: hub.conversationId)), cwd: hub.cwd,
          binding: .fresh())
        body.attachHub(hub)
        defer { body.detachForClose() }
        let stream = HarnessStreamModel(body: body)
        XCTAssertEqual(stream.liveFallbackBanner?.dismissAction, .dismissExhaustedStopBanner)
        stream.dismissExhaustedStopBanner()
        XCTAssertNil(stream.liveFallbackBanner)
        hub.submitHuman("!say 手動再試行")
        pumpMain(until: { Probe.outcomes(hub).count == 2 || hub.rootExhaustedStopBanner != nil })
        XCTAssertEqual(log.texts.last, "!say 手動再試行")
        XCTAssertEqual(log.models, ["gemini-pro", "gemini-pro", "gemini-pro"])
      } else {
        try runtime.configStore.setGlobalFallbackPriority([
          Support.fake(.agy, "gemini-pro"), Support.fake(.agy, "claude-sonnet-4"),
        ])
        hub.submitHuman("!say 送信")
        Support.waitForOutcomes(in: hub, atLeast: 2)
        XCTAssertEqual(log.models, ["gemini-pro", "gemini-pro", "claude-sonnet-4"])
      }
    }
  }

  func testRetryUsesTheCompletedModelWhileSteeringIsPending() throws {
    let log = HarnessPromptLog()
    let folder = TestScratch.caseDir
    let update = folder.appendingPathComponent("update")
    let prompt = folder.appendingPathComponent("prompt")
    let steering = folder.appendingPathComponent("steering")
    let command = unprobeable(
      log,
      extra: [
        "--steering", "--add-model", "gemini-pro", "--config-update-file", update.path,
      ])
    let runtime = try runtimeForLimit(command)
    defer {
      try? Data().write(to: prompt)
      try? Data().write(to: steering)
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    try runtime.configStore.setGlobalFallbackPriority([Support.fake(.agy, "gemini-pro")])
    let workspace = UUID()
    let settings = runtime.effectiveSettingsForWorkspace(workspace)
    let hub = try Support.awaitMain {
      try await runtime.hubRegistry.openNew(
        Support.makeOptions(
          workspaceId: workspace, kind: .agy, model: "gemini-pro",
          launcher: runtime.makeAdapterLauncher { settings }))
    }
    hub.submitHuman(#"!prompt-error -32003 {"poolId":"gemini"}"#)
    Support.waitForOutcomes(in: hub, atLeast: 1)
    Support.startSteerableTurn(
      "!await-file \(prompt.path)\n!config-update claude-sonnet-4\n!say 完了", in: hub)
    try Support.queueAndSendNow("!steer after \(steering.path)", in: hub)
    var responseReceived = false
    let observer = hub.addObserver { event in
      guard case .sessionsChanged = event,
        hub.sessionSnapshot(id: "s1")?.model == "claude-sonnet-4",
        hub.hasRunningTurn
      else { return }
      if hub.acceptsSteering { return }
      responseReceived = true
    }
    defer { hub.removeObserver(observer) }
    try Data().write(to: prompt)
    pumpMain(until: { responseReceived }, "割り込み送信の応答待ち")
    let options = """
      [{"id":"model","name":"Model","category":"model","type":"select","currentValue":"gemini-pro",
      "options":[{"value":"gemini-pro","name":"Gemini"},{"value":"claude-sonnet-4","name":"Sonnet"}]}]
      """
    try Data(options.utf8).write(to: update, options: .atomic)
    pumpMain(until: { hub.sessionSnapshot(id: "s1")?.model == "gemini-pro" })
    try Data().write(to: steering)
    Support.waitForOutcomes(in: hub, atLeast: 2)
    guard case .completed(_, _, _, let meta)? = Probe.outcomes(hub).dropFirst().first else {
      return XCTFail("再試行の完了記録")
    }
    XCTAssertEqual(meta?.model, "claude-sonnet-4")
    let adapter = try runtime.adapterResolver.resolveCommand(for: .agy, settings: settings)
      .inDirectory(hub.cwd)
    XCTAssertEqual(runtime.usageStore.agyQuota(for: adapter)?.pools.first?.isExhausted, true)
  }

  func testUnidentifiedAgyQueryLimitAvoidsTimerLivelockAndResumesOnManualRefresh() throws {
    let log = HarnessPromptLog()
    let command =
      HarnessAgyConversationCommands().first + " "
      + log.launchArguments.map(ShellWord.quoted).joined(separator: " ")
    let provider = StubHarnessUsageProvider()
    let runtime = try runtimeForLimit(command, provider: provider)
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let hub = try HarnessAgyConversationCommands().open(in: runtime, workspace: UUID())
    let world = HarnessFallbackWorld(chain: [Support.fake(.agy)])
    world.installTimer(on: hub)
    let available = HarnessUsageFetchOutcome.loaded(
      pools: [HarnessFallbackFixtures.pool("gemini", fiveHour: 10, resetsIn: nil)], overage: nil)
    provider.outcomes.set([.agy: available])
    Support.awaitMainVoid {
      await runtime.usageStore.refresh(kinds: [.agy], customAdapterCommands: [.agy: command]).value
    }

    provider.outcomes.set([.agy: .failed])
    hub.submitHuman("!say 途中の回答\n!prompt-error -32003 {}")
    pumpMain(until: { world.pendingTimers.count == 1 }, "枠不明上限の回復待ち")
    world.fireLatestTimer()
    pumpMain(until: { world.timers.count == 2 && world.pendingTimers.count == 1 }, "失敗後の再予約")
    let scheduledFireAt = try XCTUnwrap(world.pendingTimers.first?.fireAt)
    world.now += 10
    hub.handleFallbackPolicyChange(.usage(.codex))
    XCTAssertEqual(world.timers.count, 2)
    XCTAssertEqual(world.pendingTimers.count, 1)
    XCTAssertEqual(world.pendingTimers.first?.fireAt, scheduledFireAt)

    provider.outcomes.set([.agy: available])
    Support.awaitMainVoid {
      await runtime.usageStore.refresh(
        kinds: [.agy], isManual: true, customAdapterCommands: [.agy: command]
      ).value
    }
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertEqual(log.models, ["fake-small", "fake-small"])
    XCTAssertEqual(world.timers.count, 2)
    XCTAssertTrue(world.pendingTimers.isEmpty)
  }

  func testUnidentifiedAgyQueryLimitResumesImmediatelyOnManualRefreshBeforeFirstTimer() throws {
    let log = HarnessPromptLog()
    let command =
      HarnessAgyConversationCommands().first + " "
      + log.launchArguments.map(ShellWord.quoted).joined(separator: " ")
    let provider = StubHarnessUsageProvider()
    let runtime = try runtimeForLimit(command, provider: provider)
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let hub = try HarnessAgyConversationCommands().open(in: runtime, workspace: UUID())
    let world = HarnessFallbackWorld(chain: [Support.fake(.agy)])
    world.installTimer(on: hub)
    let available = HarnessUsageFetchOutcome.loaded(
      pools: [HarnessFallbackFixtures.pool("gemini", fiveHour: 10, resetsIn: nil)], overage: nil)
    provider.outcomes.set([.agy: available])
    Support.awaitMainVoid {
      await runtime.usageStore.refresh(kinds: [.agy], customAdapterCommands: [.agy: command]).value
    }
    hub.submitHuman("!say 途中の回答\n!prompt-error -32003 {}")
    pumpMain(until: { world.pendingTimers.count == 1 }, "初回タイマー待機")
    Support.awaitMainVoid {
      await runtime.usageStore.refresh(
        kinds: [.agy], isManual: true, customAdapterCommands: [.agy: command]
      ).value
    }
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertEqual(log.models, ["fake-small", "fake-small"])
    XCTAssertEqual(world.timers.count, 1)
    XCTAssertTrue(world.pendingTimers.isEmpty)
  }

  func testUnidentifiedAgyLimitUntilDateClearsAfterReset() throws {
    let log = HarnessPromptLog()
    let runtime = try runtimeForLimit(unprobeable(log))
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let chain = [Support.fake(.agy)]
    try runtime.configStore.setGlobalFallbackPriority(chain)
    let hub = try HarnessAgyConversationCommands().open(in: runtime, workspace: UUID())
    let world = HarnessFallbackWorld(chain: chain)
    world.installTimer(on: hub)
    runtime.usageStore.now = { world.now }
    let reset = world.now + 60
    let timestamp = ISO8601DateFormatter().string(from: reset)
    hub.submitHuman("!say 作業中\n!prompt-error -32003 {\"resetsAt\":\"\(timestamp)\"}")
    pumpMain(until: { world.pendingTimers.count == 1 }, "期限付き枠不明上限の回復待ち")
    XCTAssertEqual(world.pendingTimers.first?.fireAt, reset + 5)

    world.now = reset - 1
    hub.handleFallbackPolicyChange(.usage(.codex))
    XCTAssertEqual(log.models, ["fake-small"])
    XCTAssertTrue(Probe.isWaitingRecovery(hub))

    world.now = reset + 5
    world.fireLatestTimer()
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertEqual(log.models, ["fake-small", "fake-small"])
    XCTAssertFalse(Probe.isWaitingRecovery(hub))
  }
}
