import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessSession` 由来別初期モデル適用（既定フォールバック vs 明示 fail-closed）と、
/// `WindowController` の制御 API・新規起動・再開起動への CLI 別既定モデル配線を検証するコアテスト。
@MainActor
final class HarnessDefaultModelEngineTests: OrbeTestCase {
  private typealias Support = HarnessEngineTestSupport

  /// 新規親の既定モデル適用・無効既定モデル時の自動フォールバック＋`.model(.fallback)` 記録、
  /// および明示 `options.model` 無効時の fail-closed 拒否を検証する。
  func testRootInitialModelDefaultFallbackAndExplicitFailClosed() throws {
    // 1. 有効な CLI 別既定モデルが適用される。
    let validHub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(kind: .claude, defaultModels: [.claude: "fake-large"]))
    }
    defer { Support.shutdown(validHub) }
    XCTAssertEqual(validHub.sessionSnapshot(id: "s1")?.model, "fake-large")
    XCTAssertFalse(
      validHub.entries(forSession: "s1").contains {
        if case .model(let entry) = $0 { return entry.result == .fallback }
        return false
      })

    // 2. 無効な既定モデルは接続失敗させず CLI 既定へフォールバックし、.connected 直後に .model(.fallback) を記録する。
    let fallbackHub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(kind: .claude, defaultModels: [.claude: "retired-model"]))
    }
    defer { Support.shutdown(fallbackHub) }
    XCTAssertEqual(fallbackHub.sessionSnapshot(id: "s1")?.model, "fake-small")
    let entries = fallbackHub.entries(forSession: "s1")
    XCTAssertGreaterThanOrEqual(entries.count, 2)
    guard case .connected(let connected) = entries[0],
      case .model(let fallback) = entries[1]
    else {
      return XCTFail("期待順序 [.connected, .model(.fallback)] と一致しない: \(entries)")
    }
    XCTAssertEqual(connected.model, "fake-small")
    XCTAssertEqual(fallback.result, .fallback)
    XCTAssertEqual(fallback.requested, "retired-model")
    XCTAssertEqual(fallback.current, "fake-small")

    // 3. 明示 options.model が無効なら fail-closed で起動失敗する。
    XCTAssertThrowsError(
      try Support.awaitMain {
        try await HarnessHub.start(
          Support.makeOptions(kind: .claude, model: "retired-explicit"))
      })
  }

  /// 子セッションで、役割の明示モデル無効は fail-closed、役割のモデル未指定＋無効 `defaultModels` は
  /// フォールバック継続することを検証する。
  func testChildInitialModelExplicitFailClosedVsDefaultFallback() throws {
    try Support.stageBundledOrbeMcp()
    let provider = StubHarnessContextProvider()
    provider.registerRole(
      HarnessRoleDefinition(
        identity: .init(name: "default-worker", source: .user),
        assignment: HarnessRoleAssignment(kind: .codex, model: nil)
      )
    )
    provider.registerRole(
      HarnessRoleDefinition(
        identity: .init(name: "explicit-worker", source: .user),
        assignment: HarnessRoleAssignment(kind: .codex, model: "nonexistent-explicit")
      )
    )

    let hub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(
          kind: .claude,
          defaultModels: [.codex: "retired-codex-default"],
          contextProvider: provider
        )
      )
    }
    defer { Support.shutdown(hub) }

    // 1. 役割のモデル未指定 + 無効 defaultModels[codex] → フォールバックして子ターン完了。
    let okLine = try Support.toolLine(
      "Agent", ["role": "default-worker", "prompt": "!say ok-from-fallback"])
    hub.submitHuman(okLine)
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 2)
    XCTAssertEqual(hub.sessionSnapshot(id: "s2")?.model, "fake-small")
    XCTAssertTrue(
      hub.entries(forSession: "s2").contains {
        if case .model(let m) = $0 {
          return m.result == .fallback && m.requested == "retired-codex-default"
        }
        return false
      },
      "既定由来の子はフォールバック警告を記録して続行する")

    // 2. 役割の明示モデル無効 → fail-closed で子接続失敗。
    let failLine = try Support.toolLine(
      "Agent", ["role": "explicit-worker", "prompt": "!say should-fail"])
    hub.submitHuman(failLine)
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 4)
    XCTAssertEqual(hub.sessionSnapshot(id: "s3")?.isConnected, false)
    XCTAssertTrue(
      hub.entries(forSession: "s1").contains {
        if case .delivered(let items) = $0 {
          return items.contains { $0.kind == .childFailed && $0.summary.contains("s3") }
        }
        return false
      },
      "明示モデル無効の子は fail-closed で親へ失敗報告する")
  }

  /// `WindowController` の `config_list`/`config_set` 契約、および新規起動・再開起動への
  /// workspace 実効 `harnessDefaultModels` 配線を実プロセス経由で検証する。
  func testWindowControllerControlApiFreshAndResumeDefaultModelWiring() throws {
    try Support.stageBundledOrbeMcp()
    let repo = try TempGitRepo(name: "wc-default-model-launch")
    let wsId = UUID()
    let wc = try makeDefaultModelLaunchWindowController(repo: repo, wsId: wsId)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    try verifyDefaultModelControlApi(wc: wc, wsId: wsId)

    let opened = try XCTUnwrap(
      wc.launchHarnessTab(workspaceIndex: 0, cwd: repo.root, firstInput: "hello", selects: true))
    let tab = try XCTUnwrap(wc.controlResolveTab(opened.tabId))
    let body = try XCTUnwrap(tab.harnessBody)
    pumpMain(
      until: { body.hostView.streamModel?.liveHub != nil },
      timeout: Support.timeout, "新規ハーネスタブの接続完了")
    let liveHub = try XCTUnwrap(body.hostView.streamModel?.liveHub)
    XCTAssertEqual(liveHub.sessionSnapshot(id: "s1")?.model, "fake-large")
    XCTAssertEqual(liveHub.defaultModels, [.claude: "fake-large", .codex: "fake-large"])
    Support.waitForOutcomes(in: liveHub, sessionId: "s1", atLeast: 1)

    let conversationId = liveHub.conversationId
    _ = wc.harnessHubRegistry.beginShutdown(hub: liveHub)
    pumpMain(
      until: { !wc.hasAnyLiveHarnessEntries },
      timeout: Support.timeout, "既存ハブの停止完了")
    _ = try wc.controlConfigSet(
      key: "harness-default-model-codex", value: "fake-small", scope: "workspace", workspaceId: wsId
    ).get()
    let saved = try wc.harnessRuntime.conversationStore.loadConversation(id: conversationId)
    wc.startHarnessResumeIfNeeded(
      saved: saved, body: body, tab: tab, workspace: wc.workspaces[0])
    pumpMain(
      until: {
        guard let resumed = body.hostView.streamModel?.liveHub else { return false }
        return resumed !== liveHub
      },
      timeout: Support.timeout, "再開ハーネスタブの接続完了")
    let resumedHub = try XCTUnwrap(body.hostView.streamModel?.liveHub)
    XCTAssertEqual(resumedHub.sessionSnapshot(id: "s1")?.model, "fake-large", "再開親は保存モデル維持")
    XCTAssertEqual(
      resumedHub.defaultModels, [.claude: "fake-large", .codex: "fake-small"],
      "再開起動へ最新の WS 実効 defaultModels が配線される")
  }

  private func makeDefaultModelLaunchWindowController(
    repo: TempGitRepo, wsId: UUID
  ) throws -> WindowController {
    var global = SettingsLayer()
    global[SettingKeys.harnessDefaultAgent] = HarnessAgentKind.claude.rawValue
    global[SettingKeys.harnessAdapterCommandClaude] =
      "'\(HarnessTestSupport.fakeACPPath)' --cli-style claude"
    global[SettingKeys.harnessAdapterCommandCodex] =
      "'\(HarnessTestSupport.fakeACPPath)' --cli-style codex"
    global[SettingKeys.harnessDefaultModelClaude] = "fake-small"
    global[SettingKeys.harnessDefaultModelCodex] = "fake-large"
    SettingsPersistence.saveGlobal(global)

    var wsOverride = SettingsLayer()
    wsOverride[SettingKeys.harnessDefaultModelClaude] = "fake-large"
    try JSONEncoder().encode(
      WorkspacesFile(
        version: WorkspacePersistence.version, activeWorkspace: 0,
        workspaces: [
          WorkspaceState(
            name: "main", rootPath: repo.root, activeTab: 0,
            tabs: [.terminal(cwd: repo.root)], settingsOverride: wsOverride, id: wsId)
        ])
    ).write(to: workspacesFile())
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
    return WindowController(window: OrbeWindowFake())
  }

  private func verifyDefaultModelControlApi(wc: WindowController, wsId: UUID) throws {
    let list = try XCTUnwrap(try wc.controlConfigList(workspaceId: wsId).get() as? [String: Any])
    let entries = try XCTUnwrap(list["settings"] as? [[String: Any]])
    let claude = try XCTUnwrap(
      entries.first { $0["key"] as? String == "harness-default-model-claude" })
    XCTAssertEqual(claude["type"] as? String, "string")
    XCTAssertEqual(claude["value"] as? String, "fake-large")
    XCTAssertEqual(claude["scope"] as? String, "workspace")
    XCTAssertEqual((claude["domain"] as? [String: Any])?["maxScalars"] as? Int, 256)

    if case .failure(let err) = wc.controlConfigSet(
      key: "harness-default-model-claude", value: "", scope: "global", workspaceId: nil)
    {
      XCTAssertEqual(err.code, -32602, "空文字は -32602 で拒否する")
    } else {
      XCTFail("空文字が受理された")
    }
  }
}
