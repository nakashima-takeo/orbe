import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 終了を待つ時間の上限。止まらないプロセスが 1 つあると、アプリが終わらなくなるのを防ぐ。
extension HarnessTerminationAndCloseGateTests {
  /// 上限を過ぎたら、止まりきっていなくても終了を確定する。後から止まっても、もう一度は返さない。
  func testQuitGoesOnOnceWhenAProcessOutlivesTheLimit() throws {
    let wc = try restoreWorkspaces([
      WorkspaceState(
        name: "main", rootPath: repo.root, activeTab: 0,
        tabs: [.harness(cwd: repo.root, conversationId: UUID())])
    ])
    defer { wc.finalizeHarnessForTermination() }
    let dir = TestScratch.caseDir
    let allowExit = dir.appendingPathComponent("limit-allow").path
    let pidFile = dir.appendingPathComponent("limit.pid").path
    defer { FileManager.default.createFile(atPath: allowExit, contents: Data()) }
    let script = try HarnessEngineTests.makeTimedGatedACPScript(
      named: "limit_gate.py", termFlag: dir.appendingPathComponent("limit-term").path,
      allowExit: allowExit, pidFile: pidFile)
    let (registry, workspace) = (wc.harnessHubRegistry, wc.current)
    let hub = try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(
          cwd: self.repo.root, workspaceId: workspace.id,
          launcher: { _ in
            .init(executable: script, arguments: [], environment: ["PATH": "/usr/bin:/bin"])
          },
          store: wc.harnessConversationStore,
          processTiming: .init(killGrace: 30, drainGrace: 0.2, exitWaitGrace: 1)))
    }
    workspace.tabs[0].harnessBody?.attachHub(hub)
    let child = try HarnessTestSupport.waitForPid(atPath: pidFile)
    let delegate = AppDelegate()
    delegate.hasTerminalProcessForQuit = { false }
    delegate.confirmBusy = { _, _ in true }
    delegate.shutdownLimit = 0
    var replies: [Bool] = []
    delegate.replyToShouldTerminate = { replies.append($0) }

    XCTAssertEqual(delegate.handleShouldTerminate(windowController: wc), .terminateLater)
    pumpMain(until: { !replies.isEmpty }, "上限を過ぎても、終了が確定しない")

    XCTAssertFalse(HarnessTestSupport.isProcessGone(child), "前提: 子は止まりきっていない")
    XCTAssertEqual(delegate.terminationState, .readyToTerminate)
    FileManager.default.createFile(atPath: allowExit, contents: Data())
    pumpMain(until: { !registry.hasAnyLiveEntries }, "子の停止が終わらない")
    // 無視された 2 度目の確定は、どこにも現れないので、終わりを待てない。
    XCTAssertTrue(holds(for: 0.5) { replies == [true] }, "終了を 2 度確定している: \(replies)")
  }
}
