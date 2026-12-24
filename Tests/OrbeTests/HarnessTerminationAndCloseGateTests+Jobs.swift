import AppKit
import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 動いているジョブか、登録したジョブがあるときの、終了と workspace の削除の前の確認。
extension HarnessTerminationAndCloseGateTests {
  /// 登録しただけで動いていないジョブも、履歴ごと消えるので確認する。
  func testRemovingAWorkspaceWithJobsAsksFirst() throws {
    for jobs in [
      HarnessCloseGate.WorkspaceJobs(running: 1), HarnessCloseGate.WorkspaceJobs(registered: 1),
    ] {
      let wc = try restoreWorkspaces(
        ["kept", "target"].map {
          WorkspaceState(name: $0, rootPath: repo.root, activeTab: 0, tabs: [])
        })
      defer { wc.finalizeHarnessForTermination() }
      let index = try XCTUnwrap(wc.workspaces.firstIndex { $0.name == "target" })
      let target = wc.workspaces[index].id
      var removed: [UUID] = []
      wc.onWorkspaceRemoved = { removed.append($0) }
      wc.jobsToConfirm = { $0 == target ? jobs : HarnessCloseGate.WorkspaceJobs() }

      wc.closeWorkspace(index, origin: .gesture)
      wc.window.endSheet(
        try XCTUnwrap(wc.window.attachedSheet, "\(jobs)"), returnCode: .alertSecondButtonReturn)
      XCTAssertEqual(removed, [], "取り消すと、ジョブを消さない: \(jobs)")

      wc.closeWorkspace(index, origin: .gesture)
      wc.window.endSheet(
        try XCTUnwrap(wc.window.attachedSheet, "\(jobs)"), returnCode: .alertFirstButtonReturn)
      XCTAssertEqual(removed, [target], "\(jobs)")
    }
  }

  /// 起動の直後は、登録したジョブの数がまだ分からない。0 件とみなすと、確認しないまま、ジョブが履歴ごと消える。
  func testRemovingAWorkspaceRightAfterLaunchWaitsUntilItsJobsAreKnown() throws {
    let wc = try restoreWorkspaces(
      ["kept", "target"].map {
        WorkspaceState(name: $0, rootPath: repo.root, activeTab: 0, tabs: [])
      })
    defer { wc.finalizeHarnessForTermination() }
    let index = try XCTUnwrap(wc.workspaces.firstIndex { $0.name == "target" })
    let target = wc.workspaces[index].id
    let before = launchJobRunner(wc)
    var isRegistered = false
    before.whenReady {
      isRegistered =
        (try? before.setJob(JobStoreTests.define("job"), in: target, basedOn: nil)) != nil
    }
    pumpMain(until: { isRegistered }, "前提: ジョブを登録できている")
    before.close()
    let runner = launchJobRunner(wc)
    defer { runner.close() }
    wc.connectJobs(runner)

    XCTAssertEqual(runner.phase, .preparing, "前提: ジョブの数がまだ分からない")
    wc.closeWorkspace(index, origin: .gesture)

    pumpMain(until: { wc.window.attachedSheet != nil }, "確認が出ない")
    XCTAssertEqual(runner.jobCount(in: target), 1, "確認するまで、ジョブを消さない")
    wc.window.endSheet(
      try XCTUnwrap(wc.window.attachedSheet), returnCode: .alertFirstButtonReturn)
    XCTAssertFalse(wc.workspaces.contains { $0.id == target })
    XCTAssertEqual(runner.jobCount(in: target), 0)
  }

  private func launchJobRunner(_ window: WindowController) -> JobRunner {
    JobRunner(
      extensionCatalog: { _ in nil }, workspaceFolder: { [repo] _ in repo?.root },
      harness: JobConversations(window.harnessRuntime))
  }

  /// 確認は 1 回にまとめ、失われるものの説明を、どれも省かない。登録したジョブは、消える件数も示す。
  func testOneConfirmationExplainsEverythingThatWillBeInterrupted() {
    let kinds: [HarnessCloseGate.BusyKind] = [.terminal, .harness, .job]
    for language in [Language.ja, .en] {
      let quit = HarnessCloseGate.quitAlert(kinds, language: language).informativeText
      for kind in kinds {
        let alone = HarnessCloseGate.quitAlert([kind], language: language).informativeText
        XCTAssertTrue(quit.contains(alone), "\(kind): \(quit)")
      }
      func close(harnesses: Int = 0, running: Int = 0, registered: Int = 0) -> String {
        HarnessCloseGate.closeAlert(
          count: harnesses,
          jobs: HarnessCloseGate.WorkspaceJobs(running: running, registered: registered),
          scope: .workspace, language: language
        ).informativeText
      }
      let all = close(harnesses: 2, running: 1, registered: 37)
      for alone in [close(harnesses: 1), close(running: 1), close(registered: 37)] {
        XCTAssertTrue(all.contains(alone), all)
      }
      XCTAssertTrue(all.contains("37"), all)
    }
  }
}
