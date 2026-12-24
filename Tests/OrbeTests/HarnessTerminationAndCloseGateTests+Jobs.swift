import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 動いているジョブがあるときの、終了と workspace の削除の前の確認。
extension HarnessTerminationAndCloseGateTests {
  func testRemovingAWorkspaceWithRunningJobsAsksFirst() throws {
    let wc = try restoreWorkspaces(
      ["kept", "target"].map {
        WorkspaceState(name: $0, rootPath: repo.root, activeTab: 0, tabs: [])
      })
    defer { wc.finalizeHarnessForTermination() }
    let index = try XCTUnwrap(wc.workspaces.firstIndex { $0.name == "target" })
    let target = wc.workspaces[index].id
    var removed: [UUID] = []
    wc.onWorkspaceRemoved = { removed.append($0) }
    wc.jobsToConfirm = { HarnessCloseGate.WorkspaceJobs(running: $0 == target ? 1 : 0) }

    wc.closeWorkspace(index, origin: .gesture)
    wc.window.endSheet(try XCTUnwrap(wc.window.attachedSheet), returnCode: .alertSecondButtonReturn)
    XCTAssertEqual(removed, [], "取り消すと、ジョブを止めない")

    wc.closeWorkspace(index, origin: .gesture)
    wc.window.endSheet(try XCTUnwrap(wc.window.attachedSheet), returnCode: .alertFirstButtonReturn)
    XCTAssertEqual(removed, [target])
  }

  /// 確認は 1 回にまとめ、中断されるものの説明を、どれも省かない。
  func testOneConfirmationExplainsEverythingThatWillBeInterrupted() {
    let kinds: [HarnessCloseGate.BusyKind] = [.terminal, .harness, .job]
    for language in [Language.ja, .en] {
      let quit = HarnessCloseGate.quitAlert(kinds, language: language).informativeText
      for kind in kinds {
        let alone = HarnessCloseGate.quitAlert([kind], language: language).informativeText
        XCTAssertTrue(quit.contains(alone), "\(kind): \(quit)")
      }
      func close(_ harnesses: Int, _ jobs: Int) -> String {
        HarnessCloseGate.closeAlert(
          count: harnesses, jobs: HarnessCloseGate.WorkspaceJobs(running: jobs), scope: .workspace,
          language: language
        ).informativeText
      }
      for alone in [close(1, 0), close(0, 1)] {
        XCTAssertTrue(close(2, 1).contains(alone), close(2, 1))
      }
    }
  }
}
