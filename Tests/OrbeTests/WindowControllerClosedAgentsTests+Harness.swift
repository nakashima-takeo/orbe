import AppKit
import Foundation
import OrbeSessionLog
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 閉じたエージェントパレット（`⌘⇧T`）のハーネス会話統合——同 worktree 連の右端への復元・
/// 既存タブの二重起動回避フォーカス・`.stopping` 窓での停止完了待機再開・
/// 会話 DB 利用不可時の端末継続・`restore_sessions` 非混在を守る。
///
/// 壊れると何が起きるか。閉じたハーネス会話が `⌘⇧T` に出ないか末尾へ飛ぶ。
/// 閉鎖直後に `⌘⇧T` で戻すと `.stopping` 衝突で失敗する。既に開いている会話が二重起動する。
/// ハーネス DB 障害が端末セッションの復元まで道連れにする。
@MainActor
extension WindowControllerClosedAgentsTests {
  private typealias Support = HarnessEngineTestSupport

  func makeHarnessController(
    dirA: String,
    dirB: String,
    adapterCommand: String
  ) throws -> WindowController {
    try Support.stageBundledOrbeMcp()
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] = adapterCommand
    SettingsPersistence.saveGlobal(global)
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "main", rootPath: dirA, activeTab: 0,
          tabs: [
            TabState(cwd: dirA, agent: nil, explicitTitle: nil),
            TabState(cwd: dirB, agent: nil, explicitTitle: nil),
          ])
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    return WindowController(window: OrbeWindowFake())
  }

  /// ハーネス会話を閉じて `⌘⇧T` から同じ worktree 連の右端へ復元・再開でき、
  /// 既に開いている会話は二重起動せず既存タブへフォーカスし、`restore_sessions` には混在しない。
  func testCloseRestoreInSameWorktreeRunFocusesExistingAndIsolatesRestoreSessions() throws {
    let dirA = TestScratch.caseDir.appendingPathComponent("run-a", isDirectory: true)
    let dirB = TestScratch.caseDir.appendingPathComponent("run-b", isDirectory: true)
    try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)

    let fakeCmd = "'\(HarnessTestSupport.fakeACPPath)' --cli-style claude"
    let wc = try makeHarnessController(dirA: dirA.path, dirB: dirB.path, adapterCommand: fakeCmd)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    // dirA でハーネスタブを開き 1 ターン会話して DB へ永続化してから閉じる。
    let opened = try XCTUnwrap(
      wc.launchHarnessTab(workspaceIndex: 0, cwd: dirA.path, firstInput: "!say closed-msg"))
    let originalTab = try XCTUnwrap(wc.controlResolveTab(opened.tabId))
    let convId = try XCTUnwrap(originalTab.harnessBody?.conversationId)
    pumpMain(
      until: {
        guard case .live(let hub) = originalTab.harnessBody?.binding else { return false }
        return Support.outcomeCount(in: hub) >= 1
      },
      "会話の永続化完了")
    wc.closeTab(originalTab, origin: .gesture)
    pumpMain(until: { !wc.hasAnyLiveHarnessEntries }, "閉鎖完了")

    // restore_sessions（端末専用）へハーネス会話 ID を渡しても unknown 扱いとなり混在復元されない。
    let restoreRes = try XCTUnwrap(
      try wc.controlRestoreSessions(sessionIds: [convId.uuidString]).get() as? [String: Any])
    let restoreResults = try XCTUnwrap(restoreRes["results"] as? [[String: Any]])
    XCTAssertEqual(restoreResults.first?["status"] as? String, "unknown", "restore_sessions に非混在")

    // タブ追加メニューの「会話を再開」行がハーネス閉鎖会話で有効になり、起動で ⌘⇧T パレットへ移る。
    // Enter で dirA 連の右端（index 1・dirB の手前）へ戻って .live 再開する。
    let palette = try openClosedAgentsFromTabAddMenu(wc)
    XCTAssertEqual(palette.items.map(\.anchorKey), ["harness:\(convId.uuidString)"])
    let closedItem = try XCTUnwrap(palette.items.first)
    let restoreAction = try XCTUnwrap(palette.onRestore)
    palette.activate()

    XCTAssertEqual(wc.presentedOverlay, .none)
    XCTAssertEqual(wc.current.tabs.count, 3)
    XCTAssertEqual(wc.current.tabs[1].harnessBody?.conversationId, convId, "同じ worktree 連の右端に戻る")
    XCTAssertEqual(wc.current.selectedTabIndex, 1)
    let restoredTab = wc.current.tabs[1]
    pumpMain(
      until: {
        if case .live = restoredTab.harnessBody?.binding { return true }
        return false
      },
      "復元タブが .live へ再接続")

    // 既に開いている会話の項目を再復元しても二重起動せず既存タブへフォーカスする。
    wc.select(0)
    let countBeforeDup = wc.current.tabs.count
    restoreAction(closedItem)
    XCTAssertEqual(wc.current.tabs.count, countBeforeDup, "開中会話は二重起動しない")
    XCTAssertTrue(wc.activeTab === restoredTab, "既存のハーネスタブへフォーカスする")
  }

  /// 閉鎖直後の `.stopping` 窓中に `⌘⇧T` から復元しても、停止回収完了を待って再接続が成功する。
  func testRestoreClosedHarnessDuringStoppingWindowWaitsAndSucceeds() throws {
    let dir = TestScratch.caseDir
    let dirA = dir.appendingPathComponent("stop-a", isDirectory: true)
    let dirB = dir.appendingPathComponent("stop-b", isDirectory: true)
    try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
    let termFlag = dir.appendingPathComponent("close-stop-term").path
    let allowExit = dir.appendingPathComponent("close-stop-allow").path
    let gatedScript = try HarnessEngineTests.makeTimedGatedACPScript(
      named: "closed_restore_gate.py", termFlag: termFlag, allowExit: allowExit)

    let wc = try makeHarnessController(
      dirA: dirA.path, dirB: dirB.path, adapterCommand: "'\(gatedScript)'")
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    // LIFO 順で allowExit 解放が shutdownAll より先に走るように後から登録する。
    defer { FileManager.default.createFile(atPath: allowExit, contents: Data()) }

    let opened = try XCTUnwrap(
      wc.launchHarnessTab(workspaceIndex: 0, cwd: dirA.path, firstInput: "persist-turn"))
    let tab = try XCTUnwrap(wc.controlResolveTab(opened.tabId))
    let convId = try XCTUnwrap(tab.harnessBody?.conversationId)
    pumpMain(
      until: {
        guard case .live(let hub) = tab.harnessBody?.binding else { return false }
        return Support.outcomeCount(in: hub) >= 1
      },
      "初回ターン完了・DB 保存")

    // 閉鎖直後の .stopping 窓（allowExit 未作成）のまま ⌘⇧T から復元する。
    wc.closeTab(tab, origin: .gesture)
    pumpMain(until: { FileManager.default.fileExists(atPath: termFlag) }, ".stopping 窓へ移行")
    XCTAssertTrue(wc.hasAnyLiveHarnessEntries, "前提: .stopping 窓の途中")

    // 再開時は即時応答する fake ACP へ差し替えて停止窓待機後の成功を確かめる。
    wc.applySetting(
      SettingChange(
        SettingKeys.harnessAdapterCommandClaude,
        "'\(HarnessTestSupport.fakeACPPath)' --cli-style claude"),
      scope: .global)
    wc.showClosedAgentsPalette()
    let palette = try XCTUnwrap(wc.model.closedAgentsPalette)
    XCTAssertEqual(palette.items.map(\.anchorKey), ["harness:\(convId.uuidString)"])
    palette.activate()

    let restoredTab = try XCTUnwrap(
      wc.current.tabs.first { $0.harnessBody?.conversationId == convId })
    let restoredBody = try XCTUnwrap(restoredTab.harnessBody)
    nextTurn()
    XCTAssertTrue(restoredBody.isConnecting, ".stopping 完了まで再開接続が待機する")
    XCTAssertNil(restoredBody.connectFailure, ".stopping 衝突で即失敗しない")

    FileManager.default.createFile(atPath: allowExit, contents: Data())
    pumpMain(
      until: {
        if case .live = restoredBody.binding { return true }
        return false
      },
      "停止回収完了後に自動で再開接続が成功する")
  }

  /// ハーネス会話 DB が利用不可になっても、`⌘⇧T` は閉じた端末セッションの一覧を止めずに返し続ける。
  func testClosedAgentsFallsBackToTerminalsWhenHarnessDBUnavailable() throws {
    let dirA = TestScratch.caseDir.appendingPathComponent("db-down-a", isDirectory: true)
    let dirB = TestScratch.caseDir.appendingPathComponent("db-down-b", isDirectory: true)
    try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)

    let fakeCmd = "'\(HarnessTestSupport.fakeACPPath)' --cli-style claude"
    let wc = try makeHarnessController(dirA: dirA.path, dirB: dirB.path, adapterCommand: fakeCmd)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    let termOpened = try XCTUnwrap(wc.openTab(workspaceIndex: 0, cwd: dirA.path))
    let termTab = try XCTUnwrap(wc.controlResolveTab(termOpened.tabId))
    termTab.terminalBody?.applyReport(
      AgentHookReport(agent: "claude", state: "idle", sessionId: "term-survives"))
    wc.closeTab(termTab, origin: .gesture)

    // 会話 DB を閉じて利用不可にした状態で ⌘⇧T を開いても端末側一覧は維持される。
    wc.harnessConversationStore.close()
    wc.showClosedAgentsPalette()
    XCTAssertEqual(
      wc.model.closedAgentsPalette?.items.map(\.anchorKey), ["terminal:term-survives"],
      "DB 不達時も端末セッション復元一覧は継続する")
  }

  /// 別 workspace（削除→再作成で ID が変わった同パス workspace 含む）で `⌘⇧T` 復元した会話は、
  /// DB の旧 `workspace_id` を書き換えずに維持しつつ、現在 workspace のローカル指示・役割割当を適用する。
  func testRestoreClosedHarnessInAnotherWorkspaceUsesCurrentWorkspaceContext() throws {
    let dirA = TestScratch.caseDir.appendingPathComponent("ctx-ws", isDirectory: true)
    try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
    let oldWsId = UUID()
    let currentWsId = UUID()
    let wc = try makeTwoWorkspaceContextController(
      dir: dirA.path, oldWsId: oldWsId, currentWsId: currentWsId)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    // old WS で会話を保存して閉じる。
    let opened = try XCTUnwrap(
      wc.launchHarnessTab(workspaceIndex: 0, cwd: dirA.path, firstInput: "!say created-in-old"))
    let originalTab = try XCTUnwrap(wc.controlResolveTab(opened.tabId))
    let convId = try XCTUnwrap(originalTab.harnessBody?.conversationId)
    pumpMain(
      until: {
        guard case .live(let hub) = originalTab.harnessBody?.binding else { return false }
        return Support.outcomeCount(in: hub) >= 1
      },
      "old WS で初回ターン保存")
    wc.closeTab(originalTab, origin: .gesture)
    pumpMain(until: { !wc.hasAnyLiveHarnessEntries }, "old WS タブ閉鎖完了")

    // recreated WS（別 ID）へ切替し ⌘⇧T から復元して現在 WS の指示・役割割当を観測する。
    wc.switchWorkspace(to: 1)
    wc.showClosedAgentsPalette()
    let palette = try XCTUnwrap(wc.model.closedAgentsPalette)
    XCTAssertEqual(palette.items.map(\.anchorKey), ["harness:\(convId.uuidString)"])
    palette.activate()

    let restoredTab = try XCTUnwrap(
      wc.current.tabs.first { $0.harnessBody?.conversationId == convId })
    pumpMain(
      until: {
        if case .live = restoredTab.harnessBody?.binding { return true }
        return false
      },
      "recreated WS で復元再開完了")
    guard case .live(let hub) = restoredTab.harnessBody?.binding else {
      return XCTFail(".live でない")
    }

    try assertCurrentWorkspaceContextApplied(hub: hub)
    let persisted = try wc.harnessConversationStore.loadConversation(id: convId.uuidString)
    XCTAssertEqual(persisted.workspaceId, oldWsId, "DB の conversations.workspace_id 列自体は不変維持")
  }

  private func makeTwoWorkspaceContextController(
    dir: String,
    oldWsId: UUID,
    currentWsId: UUID
  ) throws -> WindowController {
    try Support.stageBundledOrbeMcp()
    let rolesDir = HomeFolder.url.appendingPathComponent("roles", isDirectory: true)
    try FileManager.default.createDirectory(at: rolesDir, withIntermediateDirectories: true)
    try Data("---\ndescription: helper\n---\n役割本文\n".utf8)
      .write(to: rolesDir.appendingPathComponent("helper.md"))

    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] =
      "'\(HarnessTestSupport.fakeACPPath)' --cli-style claude"
    global[SettingKeys.harnessAdapterCommandCodex] =
      "'\(HarnessTestSupport.fakeACPPath)' --cli-style codex"
    SettingsPersistence.saveGlobal(global)
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(name: "old", rootPath: dir, activeTab: 0, tabs: [], id: oldWsId),
        WorkspaceState(name: "recreated", rootPath: dir, activeTab: 0, tabs: [], id: currentWsId),
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    let wc = WindowController(window: OrbeWindowFake())
    try wc.harnessConfigStore.setInstruction("old-ws-instruction", scope: .workspace(oldWsId))
    try wc.harnessConfigStore.setInstruction(
      "current-ws-instruction", scope: .workspace(currentWsId))
    try wc.harnessConfigStore.setRoleAssignment(
      HarnessRoleAssignment(kind: .claude), for: "helper", scope: .workspace(oldWsId))
    try wc.harnessConfigStore.setRoleAssignment(
      HarnessRoleAssignment(kind: .codex), for: "helper", scope: .workspace(currentWsId))
    return wc
  }

  private func assertCurrentWorkspaceContextApplied(hub: HarnessHub) throws {
    hub.submitHuman("!session-info")
    Support.waitForOutcomes(in: hub, atLeast: 2)
    let rawInfo = hub.entries(forSession: "s1").reversed().compactMap { entry -> String? in
      if case .message(let text) = entry { return text }
      return nil
    }.first
    let infoJSON = try XCTUnwrap(
      HarnessJSONValue.parse(line: Data((rawInfo ?? "").utf8))?.objectValue)
    let sysPrompt =
      infoJSON["systemPrompt"]?["content"]?.arrayValue?.first?["text"]?.stringValue ?? ""
    XCTAssertTrue(sysPrompt.contains("current-ws-instruction"), "現在 WS のローカル指示を適用する")
    XCTAssertFalse(sysPrompt.contains("old-ws-instruction"), "旧 WS のローカル指示は適用しない")

    hub.submitHuman(try Support.toolLine("Agent", ["role": "helper", "prompt": "!say child-done"]))
    pumpMain(until: { hub.sessionSnapshot(id: "s2") != nil }, "子セッション起動")
    XCTAssertEqual(
      hub.sessionSnapshot(id: "s2")?.kind, .codex, "現在 WS の役割割当（.codex）を適用する")
  }

  private func openClosedAgentsFromTabAddMenu(_ wc: WindowController) throws
    -> ClosedAgentsPaletteModel
  {
    wc.showTabAddMenu()
    let menu = try XCTUnwrap(wc.model.tabAddMenu)
    XCTAssertTrue(menu.isEnabled(.resumeSession), "ハーネス閉鎖会話でも「会話を再開」行が有効になる")
    let resumeIndex = try XCTUnwrap(menu.rows.firstIndex(of: .resumeSession))
    menu.activate(at: resumeIndex)
    XCTAssertEqual(wc.presentedOverlay, .closedAgentsPalette)
    XCTAssertNil(wc.model.tabAddMenu)
    return try XCTUnwrap(wc.model.closedAgentsPalette)
  }
}
