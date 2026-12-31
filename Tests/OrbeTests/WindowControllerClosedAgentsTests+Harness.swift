import AppKit
import Foundation
import OrbeSessionLog
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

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

  func testCloseRestoreInSameWorktreeRunFocusesExistingAndIsolatesRestoreSessions() throws {
    let dirA = TestScratch.caseDir.appendingPathComponent("run-a", isDirectory: true)
    let dirB = TestScratch.caseDir.appendingPathComponent("run-b", isDirectory: true)
    try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)

    let fakeCmd = "'\(HarnessTestSupport.fakeACPPath)' --cli-style claude"
    let wc = try makeHarnessController(dirA: dirA.path, dirB: dirB.path, adapterCommand: fakeCmd)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }

    let opened = try XCTUnwrap(
      wc.session.launchHarnessTab(workspaceIndex: 0, cwd: dirA.path, firstInput: "!say closed-msg"))
    let originalTab = try XCTUnwrap(wc.session.controlResolveTab(opened.tabId))
    let original = try XCTUnwrap(originalTab.harnessBody)
    let convId = original.conversationId
    pumpMain(
      until: {
        guard case .live(let hub) = originalTab.harnessBody?.binding else { return false }
        return Support.outcomeCount(in: hub) >= 1
      },
      "会話の永続化完了")
    let item = try XCTUnwrap(original.stash.add("控え"))
    let composer = try XCTUnwrap(wc.harnessHost(of: original)?.streamModel?.composer)
    composer.setComposing(true)
    composer.updateDraftFromUser("変換中")

    wc.closeTab(originalTab)
    let database = try wc.harnessConversationStore.requireDatabase()
    XCTAssertEqual(try database.loadComposerDraft(scope: .conversation(convId)), "変換中")
    pumpMain(until: { !wc.hasAnyLiveHarnessEntries }, "閉鎖完了")

    let restoreRes = try XCTUnwrap(
      try wc.session.controlRestoreSessions(sessionIds: [convId.uuidString], openedByJob: false)
        .get()
        as? [String: Any])
    let restoreResults = try XCTUnwrap(restoreRes["results"] as? [[String: Any]])
    XCTAssertEqual(restoreResults.first?["status"] as? String, "unknown", "restore_sessions に非混在")

    let palette = try openClosedAgentsFromTabAddMenu(wc)
    XCTAssertEqual(palette.rows.map(\.item.anchorKey), ["harness:\(convId.uuidString)"])
    let closedItem = try XCTUnwrap(palette.rows.first?.item)
    let restoreAction = try XCTUnwrap(palette.onRestore)
    palette.activate()

    XCTAssertEqual(wc.presentedOverlay, .none)
    XCTAssertEqual(wc.current.tabs.count, 3)
    XCTAssertEqual(wc.current.tabs[1].harnessBody?.conversationId, convId, "同じ worktree 連の右端に戻る")
    XCTAssertEqual(wc.store.screen.selectedTabIndex(in: wc.current), 1)
    let restoredTab = wc.current.tabs[1]
    XCTAssertEqual(restoredTab.harnessBody?.stash.items, [item])
    XCTAssertEqual(wc.harnessHost(of: restoredTab)?.streamModel?.composer.draft, "変換中")
    pumpMain(
      until: {
        if case .live = restoredTab.harnessBody?.binding { return true }
        return false
      },
      "復元タブが .live へ再接続")

    wc.session.select(0)
    let countBeforeDup = wc.current.tabs.count
    restoreAction(closedItem)
    XCTAssertEqual(wc.current.tabs.count, countBeforeDup, "開中会話は二重起動しない")
    XCTAssertTrue(wc.activeTab === restoredTab, "既存のハーネスタブへフォーカスする")
  }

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
      wc.session.finalizeHarnessForTermination()
    }
    defer { FileManager.default.createFile(atPath: allowExit, contents: Data()) }

    let opened = try XCTUnwrap(
      wc.session.launchHarnessTab(workspaceIndex: 0, cwd: dirA.path, firstInput: "persist-turn"))
    let tab = try XCTUnwrap(wc.session.controlResolveTab(opened.tabId))
    let convId = try XCTUnwrap(tab.harnessBody?.conversationId)
    pumpMain(
      until: {
        guard case .live(let hub) = tab.harnessBody?.binding else { return false }
        return Support.outcomeCount(in: hub) >= 1
      },
      "初回ターン完了・DB 保存")

    wc.closeTab(tab)
    pumpMain(until: { FileManager.default.fileExists(atPath: termFlag) }, ".stopping 窓へ移行")
    XCTAssertTrue(wc.hasAnyLiveHarnessEntries, "前提: .stopping 窓の途中")

    wc.session.applySetting(
      SettingChange(
        SettingKeys.harnessAdapterCommandClaude,
        "'\(HarnessTestSupport.fakeACPPath)' --cli-style claude"),
      scope: .global)
    wc.showClosedAgentsPalette()
    let palette = try XCTUnwrap(wc.model.closedAgentsPalette)
    XCTAssertEqual(palette.rows.map(\.item.anchorKey), ["harness:\(convId.uuidString)"])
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

  func testClosedAgentsFallsBackToTerminalsWhenHarnessDBUnavailable() throws {
    let dirA = TestScratch.caseDir.appendingPathComponent("db-down-a", isDirectory: true)
    let dirB = TestScratch.caseDir.appendingPathComponent("db-down-b", isDirectory: true)
    try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)

    let fakeCmd = "'\(HarnessTestSupport.fakeACPPath)' --cli-style claude"
    let wc = try makeHarnessController(dirA: dirA.path, dirB: dirB.path, adapterCommand: fakeCmd)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }

    let termOpened = try XCTUnwrap(wc.session.openTab(workspaceIndex: 0, cwd: dirA.path))
    let termTab = try XCTUnwrap(wc.session.controlResolveTab(termOpened.tabId))
    termTab.terminalBody?.applyReport(
      AgentHookReport(agent: "claude", state: "idle", sessionId: "term-survives"))
    wc.closeTab(termTab)

    wc.harnessConversationStore.close()
    wc.showClosedAgentsPalette()
    XCTAssertEqual(
      wc.model.closedAgentsPalette?.rows.map(\.item.anchorKey), ["terminal:term-survives"],
      "DB 不達時も端末セッション復元一覧は継続する")
  }

  func testRestoreClosedHarnessInAnotherWorkspaceUsesCurrentWorkspaceContext() throws {
    let dirA = TestScratch.caseDir.appendingPathComponent("ctx-ws", isDirectory: true)
    try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
    let oldWsId = UUID()
    let currentWsId = UUID()
    let wc = try makeTwoWorkspaceContextController(
      dir: dirA.path, oldWsId: oldWsId, currentWsId: currentWsId)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }

    let opened = try XCTUnwrap(
      wc.session.launchHarnessTab(
        workspaceIndex: 0, cwd: dirA.path, firstInput: "!say created-in-old"))
    let originalTab = try XCTUnwrap(wc.session.controlResolveTab(opened.tabId))
    let convId = try XCTUnwrap(originalTab.harnessBody?.conversationId)
    pumpMain(
      until: {
        guard case .live(let hub) = originalTab.harnessBody?.binding else { return false }
        return Support.outcomeCount(in: hub) >= 1
      },
      "old WS で初回ターン保存")
    wc.closeTab(originalTab)
    pumpMain(until: { !wc.hasAnyLiveHarnessEntries }, "old WS タブ閉鎖完了")

    wc.session.switchWorkspace(to: 1)
    wc.showClosedAgentsPalette()
    let palette = try XCTUnwrap(wc.model.closedAgentsPalette)
    XCTAssertEqual(palette.rows.map(\.item.anchorKey), ["harness:\(convId.uuidString)"])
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
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] =
      "'\(HarnessTestSupport.fakeACPPath)' --cli-style claude"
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
