import OrbeTestSupport
import XCTest

@testable import Orbe

extension TabEventSequenceTests {
  func testAFolderChangeThatMergesTwoGroupsReportsOnlyTheFolderAndTheTitle() throws {
    let wc = try open([
      WorkspaceState(
        name: "main", rootPath: "/tmp", activeTab: 0,
        tabs: ["/tmp/g1", "/tmp/g2"].map { .terminal(cwd: $0) })
    ])
    pumpMain(until: { wc.current.tabs.allSatisfy(\.activated) }, "前提: 前面のタブが起動している")
    let (moving, staying) = (wc.current.tabs[0], wc.current.tabs[1])
    let recorder = TabEventRecorder(wc)
    defer { recorder.teardown() }

    moving.report(.pwd("/tmp/g2"))
    nextTurn()

    XCTAssertTrue(moving.group === staying.group, "前提: 連が合わさる")
    XCTAssertEqual(recorder.take(), [.pwd("/tmp/g2", moving.id), .title("t/g2", moving.id)])
  }

  func testATabChosenWhileTheWindowIsClosedTurnsIdleOnceTheWindowOpens() throws {
    let wc = try open([
      WorkspaceState(
        name: "main", rootPath: "/tmp", activeTab: 0,
        tabs: [.terminal(cwd: "/tmp"), .terminal(cwd: "/tmp")])
    ])
    pumpMain(until: { wc.current.tabs.allSatisfy(\.activated) }, "前提: 前面のタブが起動している")
    let window = try XCTUnwrap(wc.window as? OrbeWindowFake)
    let chosen = wc.current.tabs[1]
    setReportedState(chosen, "done", sessionId: "s-2")
    window.isKey = false
    window.isScreenOpen = false
    let recorder = TabEventRecorder(wc)
    defer { recorder.teardown() }

    _ = try wc.session.controlFocusTab(tabId: chosen.id).get()
    nextTurn()
    XCTAssertEqual(recorder.take(), [], "閉じている間")
    let active = try wc.session.controlListTabs(workspaceId: nil).get()
      .filter { $0["active"] as? Bool == true }
    XCTAssertEqual(active.map { $0["tabId"] as? Int }, [chosen.id])

    window.isScreenOpen = true
    window.isKey = true
    XCTAssertEqual(recorder.take(), [.state("idle", chosen.id, session: "s-2")], "開いた後")
    XCTAssertTrue(wc.visibleTab === chosen)
  }
}
