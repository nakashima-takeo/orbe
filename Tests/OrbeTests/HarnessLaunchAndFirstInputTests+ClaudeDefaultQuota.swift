import AppKit
import Foundation
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension HarnessLaunchAndFirstInputTests {
  private func makeClaudeSequenceScript(descs: [String]) throws -> String {
    let counterPath = TestScratch.caseDir.appendingPathComponent(
      "seq-\(UUID().uuidString).txt"
    ).path
    let encoded = try XCTUnwrap(
      String(bytes: try JSONEncoder().encode(descs), encoding: .utf8))
    return try HarnessTestSupport.makePythonScript(
      named: "claude_seq_\(UUID().uuidString).py",
      body: """
        import json, os, sys
        counter_path = \(String(reflecting: counterPath))
        descs = json.loads(\(String(reflecting: encoded)))
        idx = 0
        if os.path.exists(counter_path):
          with open(counter_path, "r") as f:
            idx = int(f.read().strip() or "0")
        with open(counter_path, "w") as f:
          f.write(str(idx + 1))
        desc = descs[min(idx, len(descs) - 1)]
        opts = [
          {"id": "mode", "name": "Mode", "category": "mode", "type": "select",
           "currentValue": "auto", "options": [{"value": "auto", "name": "Auto"}]},
          {"id": "model", "name": "Model", "category": "model", "type": "select",
           "currentValue": "default",
           "options": [
             {"value": "default", "name": "Default", "description": desc},
             {"value": "claude-sonnet-4-6", "name": "Sonnet 4.6"}
           ]}
        ]
        def send(obj): print(json.dumps(obj), flush=True)
        for line in sys.stdin:
          msg = json.loads(line)
          m, mid = msg.get("method"), msg.get("id")
          if m == "initialize":
            caps = {"sessionCapabilities": {"resume": {}, "systemPrompt": {}}}
            send({"jsonrpc": "2.0", "id": mid,
                  "result": {"protocolVersion": 1, "agentCapabilities": caps}})
          elif m == "session/new":
            send({"jsonrpc": "2.0", "id": mid,
                  "result": {"sessionId": f"s-{idx}", "configOptions": opts}})
          elif m == "session/set_config_option":
            for opt in opts:
              if opt["id"] == msg["params"]["configId"]:
                opt["currentValue"] = msg["params"]["value"]
            send({"jsonrpc": "2.0", "id": mid, "result": {"configOptions": opts}})
          elif m == "session/prompt":
            send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}})
        """)
  }

  private func claudeDefaultChoice(_ desc: String) -> HarnessModelChoice {
    HarnessModelChoice(
      configId: "model", currentValue: "default",
      options: [
        HarnessACPSelectOption(value: "default", name: "Default", description: desc),
        HarnessACPSelectOption(value: "claude-sonnet-4-6", name: "Sonnet 4.6"),
      ])
  }

  private func mountSwiftUI<V: View>(_ view: V, size: NSSize) -> OrbeWindowFake {
    let hosting = NSHostingView(
      rootView: view.environment(\.localization, LocalizationStore(language: .ja)))
    let window = OrbeWindowFake()
    window.setFrame(NSRect(origin: .zero, size: size), display: false)
    hosting.frame = NSRect(origin: .zero, size: size)
    window.contentView = hosting
    holdUntilTestEnds(window)
    flush(window)
    return window
  }

  func testClaudeDefaultDraftFallsBackOnReservedWeeklyPoolAndClearsBannerOnHintChange() throws {
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] = fakeACPCommand()
    global[SettingKeys.harnessAdapterCommandCodex] =
      "'\(HarnessTestSupport.fakeACPPath)' --cli-style codex"
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])], global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let config = wc.harnessConfigStore
    try config.recordManualSelection(kind: .claude, model: "default")
    try config.setPoolReserved(true, kind: .claude, poolId: "seven_day_opus")
    try config.setGlobalFallbackPriority(
      [HarnessFallbackCandidate(kind: .codex, model: "fake-large")])
    let source = wc.harnessRuntime.probeSource(for: .claude, workspaceId: wc.current.id)
    _ = wc.harnessHubRegistry.commitModelCache(
      kind: .claude, choice: claudeDefaultChoice("Opus 4.6"), origin: .acp, source: source)

    let (body1, stream1) = try launchDraft(in: wc)
    stream1.composer.updateDraftFromUser("!say fallback")
    stream1.submitComposer()
    pumpMain(
      until: {
        guard case .live(let hub) = body1.binding else { return false }
        return Support.outcomeCount(in: hub) >= 1
      },
      "claude default の実体モデル週間枠温存で退避先へ切り替わる")
    guard case .live(let hub1) = body1.binding else { return XCTFail(".live でない") }
    XCTAssertEqual(hub1.rootSession.kind, .codex)
    XCTAssertEqual(hub1.rootSession.currentModel, "fake-large")

    try config.setPoolReserved(true, kind: .codex, poolId: HarnessQuotaPool.codexBasePoolId)
    let (_, stream2) = try launchDraft(in: wc)
    stream2.composer.updateDraftFromUser("全候補不可")
    stream2.submitComposer()
    guard case .draft(.some) = stream2.screenMode else {
      return XCTFail("全候補不可バナーが出る: \(stream2.screenMode)")
    }

    _ = wc.harnessHubRegistry.commitModelCache(
      kind: .claude, choice: claudeDefaultChoice("Sonnet 4.6"), origin: .acp, source: source)
    pumpMain(
      until: { stream2.screenMode == .draft(banner: nil) },
      "default の実体ヒントが温存外モデルへ変わると全候補不可バナーを自動解除する")
  }

  func testFooterStripAndUsagePopoverReflectClaudeDefaultWeeklyQuota() throws {
    enableSwiftUIAccessibility()
    let now = DesignSceneFixtures.designOpenedAt
    let store = HarnessUsageStore(provider: StubHarnessUsageProvider())
    store.now = { now }
    let status = try XCTUnwrap(
      HarnessACPDecode.quotaStatus(
        try XCTUnwrap(
          HarnessJSONValue.parse(
            line: Data(
              (#"{"pools":[{"poolId":"seven_day_sonnet","state":"available","meters":["#
                + #"{"meterId":"seven_day_sonnet","usedPercent":30,"window":"P7D"}]},"#
                + #"{"poolId":"seven_day_opus","state":"available","meters":["#
                + #"{"meterId":"seven_day_opus","usedPercent":82,"window":"P7D"}]}]}"#).utf8)))))
    store.handleSignal(.quotaStatusUpdated(kind: .claude, status: status))

    func makeTarget(
      hints: HarnessQuotaModelHints, reserved: Set<HarnessQuotaPoolKey>
    ) -> HarnessUsageTarget {
      HarnessUsageTarget(
        readState: {
          HarnessUsageTargetState(
            activeKind: .claude, activeModel: "default", contextUsage: nil, location: nil)
        },
        usageStore: store, previewNow: now,
        policy: HarnessFallbackPolicyReader(
          reservedPools: { reserved }, modelHints: { hints }))
    }

    let opusHints = HarnessQuotaModelHints(claudeDefaultDescription: "Opus 4.6")
    let reservedOpus: Set<HarnessQuotaPoolKey> = [
      HarnessQuotaPoolKey(kind: .claude, poolId: "seven_day_opus")
    ]
    let footerWithHint = mountSwiftUI(
      HarnessUsageFooterStrip(
        target: makeTarget(hints: opusHints, reserved: reservedOpus), isOpen: false, onTap: {}),
      size: NSSize(width: 480, height: 48))
    let textsWithHint = try accessibilityStaticTexts(in: footerWithHint)
    XCTAssertTrue(textsWithHint.contains(L10n.string(.harnessUsageReservedLabel, .ja)))
    XCTAssertTrue(textsWithHint.contains("82%"), "基本枠不在時は実体モデルの週間枠使用率を表示する")

    let footerNoHint = mountSwiftUI(
      HarnessUsageFooterStrip(
        target: makeTarget(hints: .empty, reserved: reservedOpus), isOpen: false, onTap: {}),
      size: NSSize(width: 480, height: 48))
    let textsNoHint = try accessibilityStaticTexts(in: footerNoHint)
    XCTAssertFalse(textsNoHint.contains(L10n.string(.harnessUsageReservedLabel, .ja)))

    let popoverModel = HarnessUsagePopoverModel(
      workspaceId: UUID(), tabId: 1, target: makeTarget(hints: opusHints, reserved: []))
    let popoverWindow = mountSwiftUI(
      HarnessUsagePopoverCard(model: popoverModel, maxHeight: 480).frame(width: 340),
      size: NSSize(width: 360, height: 480))
    let popoverTexts = try accessibilityStaticTexts(in: popoverWindow)
    let opusIndex = try XCTUnwrap(popoverTexts.firstIndex(of: "82%"))
    let sonnetIndex = try XCTUnwrap(popoverTexts.firstIndex(of: "30%"))
    XCTAssertLessThan(opusIndex, sonnetIndex, "Usage ポップオーバーでも実体モデル週間枠が先頭に並ぶ")
  }

  func testTabPolicyReaderPrefersTabLiveHubHintsOverNewerOtherHub() throws {
    let script = try makeClaudeSequenceScript(descs: ["Sonnet 4.6", "Opus 4.6"])
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] = "'\(script)'"
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])], global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }

    let first = try XCTUnwrap(
      wc.session.launchHarnessTab(workspaceIndex: 0, cwd: repo.root, firstInput: "first"))
    let tab1 = try XCTUnwrap(wc.session.controlResolveTab(first.tabId))
    pumpMain(
      until: {
        guard case .live(let hub) = tab1.harnessBody?.binding else { return false }
        return Support.outcomeCount(in: hub) >= 1
      },
      "タブ 1 の接続完了")

    let second = try XCTUnwrap(
      wc.session.launchHarnessTab(workspaceIndex: 0, cwd: repo.root, firstInput: "second"))
    let tab2 = try XCTUnwrap(wc.session.controlResolveTab(second.tabId))
    pumpMain(
      until: {
        guard case .live(let hub) = tab2.harnessBody?.binding else { return false }
        return Support.outcomeCount(in: hub) >= 1
      },
      "タブ 2 の接続完了")

    let stream1 = try XCTUnwrap(wc.harnessHost(of: tab1)?.streamModel)
    let stream2 = try XCTUnwrap(wc.harnessHost(of: tab2)?.streamModel)
    XCTAssertEqual(stream1.fallbackPolicy.modelHints().claudeDefaultDescription, "Sonnet 4.6")
    XCTAssertEqual(stream2.fallbackPolicy.modelHints().claudeDefaultDescription, "Opus 4.6")
  }
}

extension HarnessLaunchAndFirstInputTests {
  func testDraftOnlyClaudeCommandClearsUnavailableWithoutResumingAnotherCommand() throws {
    HarnessUsageProviderFactory.makeOverride = { StubHarnessUsageProvider() }
    var layer = SettingsLayer()
    layer[SettingKeys.harnessAdapterCommandClaude] = fakeACPCommand()
    let wc = try restoreWorkspaces([
      WorkspaceState(
        name: "main", rootPath: repo.root, activeTab: 0, tabs: [], settingsOverride: layer)
    ])
    let runtime = wc.harnessRuntime
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    try runtime.configStore.recordManualSelection(kind: .claude, model: "default")
    try runtime.configStore.setGlobalFallbackPriority([Support.fake(.claude, "default")])
    try runtime.configStore.setPoolReserved(true, kind: .claude, poolId: "seven_day_opus")
    let other = try Support.awaitMain {
      try await runtime.hubRegistry.openNew(
        Support.makeOptions(
          kind: .claude, model: "default",
          launcher: Support.fakeLauncher(defaultArgs: [
            "--add-model", "default", "--default-model-description", "Opus",
          ])))
    }
    let world = HarnessFallbackWorld(chain: [Support.fake(.claude, "default")])
    world.install(on: other)
    world.exhaust(.claude)
    other.submitHuman("!say 別の会話")
    pumpMain(until: { HarnessAutoFallbackProbe.isWaitingRecovery(other) }, "別コマンドの待機")
    let source = runtime.probeSource(for: .claude, workspaceId: wc.current.id)
    func report(_ name: String) {
      _ = runtime.hubRegistry.commitModelCache(
        kind: .claude, choice: claudeDefaultChoice(name), origin: .acp, source: source)
    }
    report("Opus")
    let (_, stream) = try launchDraft(in: wc)
    stream.composer.updateDraftFromUser("!say 下書き")
    stream.submitComposer()
    guard case .draft(.some) = stream.screenMode else { return XCTFail("起動不可の表示") }
    world.recover(.claude)
    report("Sonnet")
    pumpMain(until: { stream.screenMode == .draft(banner: nil) }, "温存対象の変更による表示の解除")
    nextTurn()
    XCTAssertEqual(world.pendingTimers.count, 1)
    XCTAssertNil(other.rootSession.recoveryWait?.pendingProbe)
    XCTAssertTrue(HarnessAutoFallbackProbe.isWaitingRecovery(other))
    world.fireLatestTimer()
    pumpMain(until: { Support.outcomeCount(in: other) >= 1 }, "別コマンド会話自体はタイマーで回復できる")
  }
}

extension HarnessLaunchAndFirstInputTests {
  func testDraftReevaluatesClaudeDefaultWhenItsClosedConversationIsReplaced() throws {
    HarnessUsageProviderFactory.makeOverride = { StubHarnessUsageProvider() }
    let script = try makeClaudeSequenceScript(descs: ["Opus", "Sonnet"])
    var layer = SettingsLayer()
    layer[SettingKeys.harnessAdapterCommandClaude] = ShellWord.quoted(script)
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])], global: layer)
    let runtime = wc.harnessRuntime
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    try runtime.configStore.recordManualSelection(kind: .claude, model: "default")
    try runtime.configStore.setGlobalFallbackPriority([Support.fake(.claude, "default")])
    try runtime.configStore.setPoolReserved(true, kind: .claude, poolId: "seven_day_opus")
    let workspace = wc.current.id
    let settings = runtime.effectiveSettingsForWorkspace(workspace)
    func openA(_ model: String) throws -> HarnessHub {
      try Support.awaitMain {
        try await runtime.hubRegistry.openNew(
          Support.makeOptions(
            workspaceId: workspace, kind: .claude, model: model,
            launcher: runtime.makeAdapterLauncher { settings }))
      }
    }
    let original = try openA("default")
    let second = UUID()
    var otherLayer = SettingsLayer()
    otherLayer[SettingKeys.harnessAdapterCommandClaude] = ShellWord.quoted(
      try makeClaudeSequenceScript(descs: ["Sonnet"]))
    let otherSettings = EffectiveSettings(otherLayer)
    runtime.effectiveSettingsForWorkspace = { $0 == second ? otherSettings : settings }
    let other = try Support.awaitMain {
      try await runtime.hubRegistry.openNew(
        Support.makeOptions(
          workspaceId: second, kind: .claude, model: "default",
          launcher: runtime.makeAdapterLauncher { otherSettings }))
    }
    original.prepareShutdown(inquiryEnding: .closed)
    let world = HarnessFallbackWorld(chain: [Support.fake(.claude, "default")])
    world.install(on: other)
    world.exhaust(.claude)
    other.submitHuman("!say 別の会話")
    pumpMain(until: { HarnessAutoFallbackProbe.isWaitingRecovery(other) })
    let (_, stream) = try launchDraft(in: wc)
    stream.composer.updateDraftFromUser("!say 下書き")
    stream.submitComposer()
    guard case .draft(.some) = stream.screenMode else { return XCTFail("下書きの起動不可表示") }
    Support.awaitMainVoid { await runtime.usageStore.refresh(force: false).value }
    XCTAssertTrue(HarnessAutoFallbackProbe.isWaitingRecovery(other))
    world.recover(.claude)
    _ = try openA("claude-sonnet-4-6")
    pumpMain(until: { stream.screenMode == .draft(banner: nil) }, "下書きの週間枠の更新")
    nextTurn()
    XCTAssertEqual(world.pendingTimers.count, 1)
    XCTAssertNil(other.rootSession.recoveryWait?.pendingProbe)
    XCTAssertTrue(HarnessAutoFallbackProbe.isWaitingRecovery(other))
    world.fireLatestTimer()
    pumpMain(until: { Support.outcomeCount(in: other) >= 1 }, "別コマンド会話自体はタイマーで回復できる")
  }
}
