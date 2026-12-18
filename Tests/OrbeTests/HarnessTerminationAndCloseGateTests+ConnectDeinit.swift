import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 新規接続（`startFreshHarnessConnect`）および再開接続（`startHarnessResumeIfNeeded`）の `await` 待機中に
/// `WindowController` への外部強参照を手放しても強参照循環せず `deinit` が発火し、
/// 同期 `SIGTERM`・両 SQLite `EXCLUSIVE` ロック解放の安全網が機能することを守る。
///
/// 壊れると何が起きるか。接続待機タスクが `WindowController`（`self`）を強参照し続け、
/// 外部解放後も `deinit` が呼ばれず子プロセスと SQLite 排他ロックが永久に残留する。
extension HarnessTerminationAndCloseGateTests {
  /// 新規接続・再開接続それぞれのハンドシェイク待機中に `WindowController` を手放すと
  /// 強参照循環せず `deinit` が発火し、両 DB 排他ロック解放と同期 `SIGTERM` 安全網が働く。
  func testWindowControllerDeinitFiresDuringNewAndResumeConnectAwait() throws {
    try Support.stageBundledOrbeMcp()
    try verifyDeinitDuringConnect(mode: .new)
    try verifyDeinitDuringConnect(mode: .resume)
  }

  private enum ConnectDeinitMode: String {
    case new
    case resume
  }

  private func verifyDeinitDuringConnect(mode: ConnectDeinitMode) throws {
    let dir = TestScratch.caseDir
    let holdInit = dir.appendingPathComponent("deinit-\(mode.rawValue)-hold").path
    let termFlag = dir.appendingPathComponent("deinit-\(mode.rawValue)-term").path
    let allowExit = dir.appendingPathComponent("deinit-\(mode.rawValue)-allow").path
    let pidPath = dir.appendingPathComponent("deinit-\(mode.rawValue).pid").path
    defer {
      FileManager.default.createFile(atPath: holdInit, contents: Data())
      FileManager.default.createFile(atPath: allowExit, contents: Data())
    }

    let script = try HarnessEngineTests.makeTimedGatedACPScript(
      named: "deinit_\(mode.rawValue)_connect.py",
      termFlag: termFlag,
      allowExit: allowExit,
      pidFile: pidPath,
      holdInitializeUntil: holdInit
    )
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] = "'\(script)'"
    SettingsPersistence.saveGlobal(global)

    let convId = UUID()
    let repoRoot = repo.root
    if mode == .resume {
      seedConnectDeinitConversation(id: convId, cwd: repoRoot)
    }

    weak var weakWC: WindowController?
    let childPid: pid_t = try autoreleasepool {
      let tabs: [TabState] =
        mode == .resume ? [.harness(cwd: repoRoot, conversationId: convId)] : []
      let wc = try restoreWorkspaces([
        WorkspaceState(name: "main", rootPath: repoRoot, activeTab: 0, tabs: tabs)
      ])
      weakWC = wc
      let body: HarnessTabBody
      if mode == .new {
        let opened = try XCTUnwrap(
          wc.launchHarnessTab(workspaceIndex: 0, cwd: repoRoot, firstInput: "接続待機中の初回入力"))
        body = try XCTUnwrap(wc.controlResolveTab(opened.tabId)?.harnessBody)
      } else {
        body = try XCTUnwrap(wc.current.tabs.first?.harnessBody)
      }
      let pid = try HarnessTestSupport.waitForPid(atPath: pidPath)
      XCTAssertTrue(body.isConnecting, "\(mode.rawValue): 接続 await 待機中")
      return pid
    }
    defer { _ = kill(childPid, SIGKILL) }

    nextTurn()
    XCTAssertNil(weakWC, "\(mode.rawValue): 接続待機中でも WindowController が強参照循環せず deinit される")

    let reopenedConv = HarnessConversationStore.open(pruneOnOpen: false)
    defer { reopenedConv.close() }
    let reopenedConfig = HarnessConfigStore.open()
    defer { reopenedConfig.close() }
    XCTAssertTrue(reopenedConv.isAvailable, "\(mode.rawValue): deinit で会話 DB 排他ロックが解放される")
    XCTAssertTrue(reopenedConfig.isAvailable, "\(mode.rawValue): deinit で設定 DB 排他ロックが解放される")

    pumpMain(
      until: { FileManager.default.fileExists(atPath: termFlag) },
      "\(mode.rawValue): deinit 安全網でハンドシェイク中プロセスへ SIGTERM が届く")
    FileManager.default.createFile(atPath: allowExit, contents: Data())
    XCTAssertTrue(HarnessTestSupport.waitForProcessExit(childPid))
  }

  private func seedConnectDeinitConversation(id: UUID, cwd: String) {
    let store = HarnessConversationStore.open(pruneOnOpen: false)
    defer { store.close() }
    let now = Date(timeIntervalSince1970: 1_760_000_000)
    XCTAssertTrue(
      store.syncConversation(
        .init(
          conversationId: id.uuidString, cwd: cwd, workspaceId: UUID(), workspaceRootPath: cwd,
          title: "再開待ち解放", createdAt: now, updatedAt: now, clearClosure: false,
          sessions: [
            .init(
              id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
              model: "fake-small", agentSessionId: "agent-s1", startSeq: 0,
              newEntries: [.message(text: "hello")])
          ])))
  }
}
