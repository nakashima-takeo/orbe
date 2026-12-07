import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ハーネス接続の停止待ち（`.stopping` 待機）後の再評価契約——
/// 待機中のタブ閉鎖・workspace 離脱時の不要な `openResumed` 抑止と、
/// 待機中に変更された最新 `workspace.rootPath` の反映を守る。
@MainActor
extension WindowControllerClosedAgentsTests {
  private typealias StoppingSupport = HarnessEngineTestSupport

  /// 既定再開経路の停止待ち中にタブが閉じられた・workspace から離脱した場合は不要な `openResumed` が走らず、
  /// 共通接続計画の停止待ち中に `workspace.rootPath` が変わった場合は最新のパスで接続される。
  func testStoppingWaitSkipsResumeAfterDetachAndReadsLatestWorkspaceRootPath() throws {
    let dir = TestScratch.caseDir
    let dirA = dir.appendingPathComponent("reeval-a", isDirectory: true)
    let dirB = dir.appendingPathComponent("reeval-b", isDirectory: true)
    let dirUpdated = dir.appendingPathComponent("reeval-updated", isDirectory: true)
    for url in [dirA, dirB, dirUpdated] {
      try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    let termFlag = dir.appendingPathComponent("reeval-term").path
    let allowExit = dir.appendingPathComponent("reeval-allow").path
    let gated = try HarnessEngineTests.makeTimedGatedACPScript(
      named: "reeval_stop_gate.py", termFlag: termFlag, allowExit: allowExit)

    let wc = try makeHarnessController(
      dirA: dirA.path, dirB: dirB.path, adapterCommand: "'\(gated)'")
    defer {
      StoppingSupport.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    defer { FileManager.default.createFile(atPath: allowExit, contents: Data()) }

    try verifyStoppingWaitSkipsResumeWhenClosedOrDetached(
      wc: wc, dirA: dirA.path, termFlag: termFlag, allowExit: allowExit)
    try verifyStoppingWaitReadsUpdatedWorkspaceRootPath(
      wc: wc, dirA: dirA.path, updatedRoot: dirUpdated.path)
  }

  private func verifyStoppingWaitSkipsResumeWhenClosedOrDetached(
    wc: WindowController,
    dirA: String,
    termFlag: String,
    allowExit: String
  ) throws {
    let launchLog = TestScratch.caseDir.appendingPathComponent("resume-launch.log").path
    let recordingAdapter = try makeLaunchRecordingACPWrapper(
      named: "record_resume_acp.sh", logPath: launchLog)
    let opened = try XCTUnwrap(
      wc.launchHarnessTab(workspaceIndex: 0, cwd: dirA, firstInput: "persist-for-skip"))
    let tab = try XCTUnwrap(wc.controlResolveTab(opened.tabId))
    let convId = try XCTUnwrap(tab.harnessBody?.conversationId)
    pumpMain(
      until: {
        guard case .live(let hub) = tab.harnessBody?.binding else { return false }
        return StoppingSupport.outcomeCount(in: hub) >= 1
      },
      "初回ターン完了・DB 保存")

    wc.closeTab(tab, origin: .gesture)
    pumpMain(until: { FileManager.default.fileExists(atPath: termFlag) }, ".stopping 窓へ移行")
    wc.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, "'\(recordingAdapter)'"),
      scope: .global)

    // 1. 停止待ち中にタブを閉じた場合は openResumed を起動しない。
    let closedTab = try restoreFromClosedAgents(wc: wc, conversationId: convId)
    let closedBody = try XCTUnwrap(closedTab.harnessBody)
    nextTurn()
    XCTAssertTrue(closedBody.isConnecting)
    wc.closeTab(closedTab, origin: .controlAPI)

    // 2. 停止待ち中にタブが workspace から離脱した場合も、待機後再評価で openResumed を起動しない。
    let detachedTab = try restoreFromClosedAgents(wc: wc, conversationId: convId)
    let detachedBody = try XCTUnwrap(detachedTab.harnessBody)
    nextTurn()
    XCTAssertTrue(detachedBody.isConnecting)
    _ = wc.store.removeTab(detachedTab, origin: .controlAPI)
    defer { detachedBody.detachForClose() }

    FileManager.default.createFile(atPath: allowExit, contents: Data())
    pumpMain(
      until: {
        !wc.hasAnyLiveHarnessEntries && !closedBody.isConnecting && !detachedBody.isConnecting
      },
      "停止完了と待機タスク終了")
    nextTurn()
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: launchLog),
      "停止待ち中に閉鎖・離脱した再開タブでは不要な openResumed が走らない")
    XCTAssertFalse(wc.hasAnyLiveHarnessEntries)
  }

  private func verifyStoppingWaitReadsUpdatedWorkspaceRootPath(
    wc: WindowController,
    dirA: String,
    updatedRoot: String
  ) throws {
    let dir = TestScratch.caseDir
    let termFlag = dir.appendingPathComponent("root-update-term").path
    let allowExit = dir.appendingPathComponent("root-update-allow").path
    defer { FileManager.default.createFile(atPath: allowExit, contents: Data()) }
    let gated = try HarnessEngineTests.makeTimedGatedACPScript(
      named: "root_update_gate.py", termFlag: termFlag, allowExit: allowExit)
    let freshId = UUID()
    let hub = try StoppingSupport.awaitMain {
      try await wc.harnessHubRegistry.openNew(
        StoppingSupport.makeOptions(
          conversationId: freshId.uuidString, cwd: dirA, workspaceId: wc.current.id,
          workspaceRootPath: dirA,
          launcher: { _ in
            .init(executable: gated, arguments: [], environment: ["PATH": "/usr/bin:/bin"])
          }))
    }
    _ = wc.harnessHubRegistry.beginShutdown(conversationId: hub.conversationId)
    pumpMain(until: { FileManager.default.fileExists(atPath: termFlag) }, "新規接続用の .stopping 窓")

    wc.applySetting(
      SettingChange(
        SettingKeys.harnessAdapterCommandClaude,
        "'\(HarnessTestSupport.fakeACPPath)' --cli-style claude"),
      scope: .global)
    let opened = try XCTUnwrap(
      wc.openHarnessTab(workspaceIndex: 0, cwd: dirA, conversationId: freshId, selects: true))
    let freshTab = try XCTUnwrap(wc.controlResolveTab(opened.tabId))
    let freshBody = try XCTUnwrap(freshTab.harnessBody)
    wc.startNewHarnessIfNeeded(body: freshBody, tab: freshTab, workspace: wc.current)
    nextTurn()
    XCTAssertTrue(freshBody.isConnecting, "前提: 停止待ち中")

    wc.current.rootPath = updatedRoot
    FileManager.default.createFile(atPath: allowExit, contents: Data())
    pumpMain(
      until: {
        if case .live = freshBody.binding { return true }
        return false
      },
      "停止待ち後に最新 workspace.rootPath で接続完了")
    guard case .live(let reopenedHub) = freshBody.binding else { return XCTFail(".live を期待") }
    XCTAssertEqual(reopenedHub.workspaceRootPath, updatedRoot, "停止待ち後に最新 rootPath を適用する")
  }

  private func restoreFromClosedAgents(wc: WindowController, conversationId: UUID) throws
    -> WorkspaceTab
  {
    wc.showClosedAgentsPalette()
    let palette = try XCTUnwrap(wc.model.closedAgentsPalette)
    XCTAssertEqual(palette.items.map(\.anchorKey), ["harness:\(conversationId.uuidString)"])
    palette.activate()
    return try XCTUnwrap(wc.current.tabs.first { $0.harnessBody?.conversationId == conversationId })
  }

  private func makeLaunchRecordingACPWrapper(named name: String, logPath: String) throws -> String {
    let url = TestScratch.caseDir.appendingPathComponent(name)
    let script = """
      #!/bin/sh
      echo started >> '\(logPath)'
      exec '\(HarnessTestSupport.fakeACPPath)' --cli-style claude
      """
    try Data(script.utf8).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    return url.path
  }
}
