import AppKit
import Foundation
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension SettingsPaletteHarnessFallbackTests {
  private func makeClaudeQuotaStore(opusExhausted: Bool) throws -> HarnessUsageStore {
    let store = HarnessUsageStore(provider: StubHarnessUsageProvider())
    store.now = { HarnessFallbackFixtures.now }
    let opusPct = opusExhausted ? 100 : 15
    let opusState = opusExhausted ? "exhausted" : "available"
    let raw = """
      {"pools":[{"poolId":"plan","state":"available","meters":[\
      {"meterId":"five_hour","usedPercent":10,"window":"PT5H"}]},\
      {"poolId":"seven_day_opus","state":"\(opusState)","meters":[\
      {"meterId":"seven_day_opus","usedPercent":\(opusPct),"window":"P7D"}]},\
      {"poolId":"seven_day_sonnet","state":"available","meters":[\
      {"meterId":"seven_day_sonnet","usedPercent":20,"window":"P7D"}]}]}
      """
    let status = try XCTUnwrap(
      HarnessACPDecode.quotaStatus(try XCTUnwrap(HarnessJSONValue.parse(line: Data(raw.utf8)))))
    store.handleSignal(.quotaStatusUpdated(kind: .claude, status: status))
    return store
  }

  func renderRowTexts(_ item: PaletteModel.RowItem) throws -> [String] {
    enableSwiftUIAccessibility()
    let view = try XCTUnwrap(item.customContent)
      .frame(width: 440, height: 32)
      .environment(\.localization, LocalizationStore(language: .ja))
    let window = OrbeWindowFake()
    window.setFrame(NSRect(x: 0, y: 0, width: 460, height: 48), display: false)
    let hosting = NSHostingView(rootView: view)
    hosting.frame = NSRect(x: 0, y: 0, width: 460, height: 48)
    window.contentView = hosting
    holdUntilTestEnds(window)
    flush(window)
    return try accessibilityStaticTexts(in: window)
  }

  private func makeDualClaudeScript() throws -> String {
    let counterPath = TestScratch.caseDir.appendingPathComponent(
      "settings-seq-\(UUID().uuidString).txt"
    ).path
    return try HarnessTestSupport.makePythonScript(
      named: "settings_preferred_hub_\(UUID().uuidString).py",
      body: """
        import json, os, sys
        counter_path = \(String(reflecting: counterPath))
        descs = ["Sonnet 4.6", "Opus 4.6"]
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
            send({"jsonrpc": "2.0", "id": mid, "result": {"configOptions": opts}})
          elif m == "session/prompt":
            send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}})
        """)
  }

  func testFallbackChainReflectsClaudeDefaultWeeklyQuotaAndRebuildsOnPolicySignal() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    try store.setGlobalFallbackPriority(
      [HarnessFallbackCandidate(kind: .claude, model: "default")])
    let usageStore = try makeClaudeQuotaStore(opusExhausted: true)
    var currentHint = HarnessQuotaModelHints(claudeDefaultDescription: "Opus 4.6")
    let signals = HarnessFallbackPolicySignals()
    let context = HarnessSettingsContext(
      configStore: store, workspaceId: workspaceId, workspaceName: "orbe-ws",
      repositoryTarget: nil,
      userRoot: TestScratch.caseDir.appendingPathComponent("fb-default-user", isDirectory: true),
      scheduleDebounce: { _, _ in {} }, copyToClipboard: { _ in },
      resolveModelOptions: { kind in
        guard kind == .claude else { return .empty }
        return HarnessModelCatalogResolvedOptions(
          source: .cached,
          options: [
            HarnessModelCatalogOption(
              value: "default", displayName: "Default", displayValue: "default")
          ], quotaHints: currentHint)
      },
      usageStore: usageStore, policySignals: signals)

    let palette = makePalette(context: context)
    let command = "'\(HarnessTestSupport.fakeACPPath)' --cli-style claude"
    palette.values.apply(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, command), scope: .workspace)
    palette.openSubpalette(.harnessFallback)
    let index = try row("default (claude)", in: palette)
    let textsBefore = try renderRowTexts(palette.render.rows[index])
    XCTAssertTrue(
      textsBefore.contains(L10n.string(.settingsHarnessFallbackStatusLimit, .ja)),
      "Opus の週間枠が上限に達した場合は優先順に上限を表示する")

    currentHint = HarnessQuotaModelHints(claudeDefaultDescription: "Sonnet 4.6")
    signals.bump()
    XCTAssertTrue(
      waitUntil {
        (try? self.renderRowTexts(palette.render.rows[index]))?.contains("5h 10%") == true
      },
      "policySignals 更新で優先順一覧が再構築され通常使用率表示へ切り替わる")
  }

  func testExternalNoteChangesRefreshPriorityRowAndPromptPreviewOnReentry() throws {
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer { runtime.finalizeForTermination() }
    let store = runtime.configStore
    func save(_ note: String) throws {
      try store.setGlobalFallbackPriority([
        HarnessFallbackCandidate(kind: .claude, model: "default", note: note)
      ])
    }
    try save("設計資料の作成")
    let context = HarnessSettingsContext(
      configStore: store, workspaceId: workspaceId, workspaceName: "orbe-ws",
      repositoryTarget: nil, userRoot: TestScratch.caseDir,
      scheduleDebounce: { _, _ in {} }, copyToClipboard: { _ in },
      policySignals: runtime.policySignals)
    let palette = open(context: context)
    let summary = try XCTUnwrap(palette.harnessSession?.extensionSummary)
    var changes: [HarnessConfigChangeKind] = []
    let listener = summary.addListener { changes.append($0) }
    defer { summary.removeListener(listener) }
    let index = try row("default (claude)", in: palette)
    XCTAssertTrue(try renderRowTexts(palette.render.rows[index]).contains("設計資料の作成"))
    try save("実装方針の検討")
    XCTAssertEqual(changes, [.fallbackPriorityNotes])
    XCTAssertTrue(
      waitUntil {
        (try? self.renderRowTexts(palette.render.rows[index]))?.contains("実装方針の検討") == true
      })

    func preview() throws -> HarnessPromptPreviewModel {
      palette.render.onLeft()
      palette.openSubpalette(.harnessPromptPreview)
      return try XCTUnwrap(
        (palette.activeSubpalette as? HarnessPromptPreviewSubpaletteController)?.previewModel)
    }
    let first = try preview()
    XCTAssertTrue(first.preview.text.contains("実装方針の検討"))
    try save("回帰テストの作成")
    XCTAssertTrue(first.preview.text.contains("実装方針の検討"))
    let reopened = try preview()
    XCTAssertTrue(reopened.preview.text.contains("回帰テストの作成"))
    XCTAssertFalse(reopened.preview.text.contains("実装方針の検討"))
    XCTAssertEqual(changes, [.fallbackPriorityNotes, .fallbackPriorityNotes])
  }

  private func launchConnectedTab(
    in wc: WindowController, cwd: String, input: String
  ) throws -> WorkspaceTab {
    let opened = try XCTUnwrap(
      wc.session.launchHarnessTab(workspaceIndex: 0, cwd: cwd, firstInput: input))
    let tab = try XCTUnwrap(wc.session.controlResolveTab(opened.tabId))
    pumpMain(
      until: {
        guard case .live(let hub) = tab.harnessBody?.binding else { return false }
        return HarnessEngineTestSupport.outcomeCount(in: hub) >= 1
      },
      "タブ \(input) 接続完了")
    return tab
  }

  private func fallbackDefaultRowTexts(in wc: WindowController) throws -> [String] {
    wc.openHarnessFallbackSettings()
    let palette = try XCTUnwrap(wc.model.settingsPalette)
    let idx = try row("default (claude)", in: palette)
    return try renderRowTexts(palette.render.rows[idx])
  }

  func testSettingsPaletteUsesGlobalClaudeDefaultRegardlessOfSelectedTab() throws {
    try HarnessEngineTestSupport.stageBundledOrbeMcp()
    let repo = try TempGitRepo(name: "settings-pref-hub")
    let script = try makeDualClaudeScript()
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] = "'\(script)'"
    SettingsPersistence.saveGlobal(global)
    try JSONEncoder().encode(
      WorkspacesFile(
        version: WorkspacePersistence.version, activeWorkspace: 0,
        workspaces: [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])])
    ).write(to: workspacesFile())
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))

    let wc = WindowController(window: OrbeWindowFake())
    defer {
      HarnessEngineTestSupport.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let tab1 = try launchConnectedTab(in: wc, cwd: repo.root, input: "tab1")
    let tab2 = try launchConnectedTab(in: wc, cwd: repo.root, input: "tab2")
    try wc.harnessConfigStore.setGlobalFallbackPriority(
      [HarnessFallbackCandidate(kind: .claude, model: "default")])
    let rawQuota =
      #"{"pools":[{"poolId":"plan","state":"available","meters":["#
      + #"{"meterId":"five_hour","usedPercent":10,"window":"PT5H"}]},"#
      + #"{"poolId":"seven_day_opus","state":"exhausted","meters":["#
      + #"{"meterId":"seven_day_opus","usedPercent":100,"window":"P7D"}]},"#
      + #"{"poolId":"seven_day_sonnet","state":"available","meters":["#
      + #"{"meterId":"seven_day_sonnet","usedPercent":20,"window":"P7D"}]}]}"#
    let quotaStatus = try XCTUnwrap(
      HarnessACPDecode.quotaStatus(
        try XCTUnwrap(HarnessJSONValue.parse(line: Data(rawQuota.utf8)))))
    wc.harnessRuntime.usageStore.handleSignal(
      .quotaStatusUpdated(kind: .claude, status: quotaStatus))

    XCTAssertEqual(
      wc.harnessHubRegistry.quotaModelHints(preferredHub: nil).claudeDefaultDescription, "Opus 4.6")
    for tab in [tab1, tab2] {
      wc.session.select(.tab(tab))
      let texts = try fallbackDefaultRowTexts(in: wc)
      XCTAssertTrue(texts.contains(L10n.string(.settingsHarnessFallbackStatusLimit, .ja)))
      XCTAssertFalse(texts.contains("5h 10%"))
      wc.dismissPalette()
    }
    try checkOtherClaudeCommand(in: wc, connected: tab2, cwd: repo.root)
  }

  private func checkOtherClaudeCommand(
    in wc: WindowController, connected: WorkspaceTab, cwd: String
  ) throws {
    let replacement = "'\(try makeDualClaudeScript())'"
    wc.settingsStore.applyGlobal(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, replacement))
    let source = wc.harnessRuntime.probeSource(for: .claude, workspaceId: wc.current.id)
    let choice = HarnessModelChoice(
      configId: "model", currentValue: "default",
      options: [.init(value: "default", name: "Default", description: "Sonnet 4.6")])
    XCTAssertEqual(
      wc.harnessHubRegistry.commitModelCache(
        kind: .claude, choice: choice, origin: .acp, source: source), .saved)
    let opened = try XCTUnwrap(
      wc.session.launchHarnessTab(
        workspaceIndex: 0, cwd: cwd, firstInput: nil))
    let tab = try XCTUnwrap(wc.session.controlResolveTab(opened.tabId))
    let body = try XCTUnwrap(tab.harnessBody)
    let draft = try XCTUnwrap(wc.harnessHost(of: body)?.streamModel)
    for reserved in [true, false] {
      try wc.harnessConfigStore.setPoolReserved(reserved, kind: .claude, poolId: "seven_day_sonnet")
      let texts = try fallbackDefaultRowTexts(in: wc)
      XCTAssertFalse(texts.contains(L10n.string(.settingsHarnessFallbackStatusLimit, .ja)))
      XCTAssertEqual(texts.contains("5h 10%"), !reserved)
      wc.dismissPalette()
      draft.openModelPalette()
      let row = try XCTUnwrap(
        wc.model.harnessModelPalette?.content.rows.first { $0.id == "claude/option/default" })
      XCTAssertEqual(row.isUnavailable, reserved)
      wc.dismissPalette()
    }
    wc.session.select(.tab(connected))
    let stream = try XCTUnwrap(
      wc.harnessHost(of: try XCTUnwrap(connected.harnessBody))?.streamModel)
    stream.openModelPalette()
    XCTAssertEqual(
      wc.model.harnessModelPalette?.content.rows.first { $0.id == "claude/option/default" }?
        .isUnavailable, true)
    wc.dismissPalette()
    wc.session.select(.tab(tab))
    draft.composer.updateDraftFromUser("送信先の確認")
    draft.submitComposer()
    pumpMain(until: {
      guard case .live(let hub) = body.binding else { return false }
      return HarnessEngineTestSupport.outcomeCount(in: hub) == 1
    })
    guard case .live(let hub) = body.binding else { return XCTFail("下書きからの接続") }
    XCTAssertEqual(hub.sessionSnapshot(id: "s1")?.model, "default")
    XCTAssertEqual(wc.harnessQuotaModelHints(for: tab).claudeDefaultDescription, "Sonnet 4.6")
  }
}
