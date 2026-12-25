import OrbeTestSupport
import XCTest

@testable import Orbe

extension WindowControllerRestoreTests {
  private var recordFile: URL { TestScratch.caseDir.appendingPathComponent("tab-ids.json") }

  private func openTab(_ wc: WindowController) throws -> WorkspaceTab {
    let opened = try XCTUnwrap(wc.openTab(workspaceIndex: wc.activeWorkspace, cwd: "/tmp"))
    return try XCTUnwrap(wc.current.tabs.first { $0.id == opened.tabId })
  }

  @MainActor func testNumbersOfClosedAndUnsavedTabsAreNotReusedAfterRelaunch() throws {
    let closed: Int
    let unsaved: Int
    do {
      let wc = WindowController()
      defer { wc.finalizeHarnessForTermination() }
      let tab = try openTab(wc)
      closed = tab.id
      wc.closeTab(tab, origin: .controlAPI)
      wc.flushSave()
      unsaved = try openTab(wc).id
    }

    let wc = WindowController()
    XCTAssertEqual(wc.current.tabs.count, 1, "前提: 閉じたタブと、保存されないままアプリが終了したタブは戻らない")
    let opened = try openTab(wc).id

    XCTAssertNotEqual(opened, closed, "閉じたタブの番号は使わない")
    XCTAssertNotEqual(opened, unsaved, "保存されないままアプリが終了したタブの番号は使わない")
  }

  @MainActor func testNumberingContinuesFromTheHighestSavedNumberWhenTheRecordIsLostOrBehind()
    throws
  {
    for isLost in [true, false] {
      let (kept, closed, following) = (TestTabIds.next(), TestTabIds.next(), TestTabIds.next())
      WorkspacePersistence.save(
        WorkspacesFile(
          version: WorkspacePersistence.version, activeWorkspace: 0,
          workspaces: [
            WorkspaceState(
              name: "a", rootPath: "/tmp", activeTab: 0,
              tabs: [.terminal(cwd: "/tmp", id: kept), .terminal(cwd: "/tmp", id: closed)])
          ]))
      if isLost {
        try FileManager.default.removeItem(at: recordFile)
      } else {
        try Data(#"{"last":\#(kept)}"#.utf8).write(to: recordFile)
      }
      do {
        let wc = WindowController()
        defer { wc.finalizeHarnessForTermination() }
        wc.closeTab(wc.current.tabs.first { $0.id == closed }, origin: .controlAPI)
        wc.flushSave()
      }

      let wc = WindowController()
      defer { wc.finalizeHarnessForTermination() }
      let opened = try openTab(wc).id

      XCTAssertEqual(
        opened, following,
        "記録が\(isLost ? "失われた" : "遅れている")とき、残っているタブの番号も、その後に閉じたタブの番号も使わない")
    }
  }

  func testTabsWithoutAUsableNumberAreRestoredWithNumbersFollowingTheRecord() throws {
    let kept = TestTabIds.next()
    let last = TestTabIds.next()
    let following = (0..<5).map { _ in TestTabIds.next() }
    try Data(#"{"last":\#(last)}"#.utf8).write(to: recordFile)
    let json = """
      {"version":5,"activeWorkspace":0,"workspaces":[
        {"name":"front","rootPath":"/tmp","activeTab":0,"tabs":[]},
        {"name":"a","rootPath":"/tmp","activeTab":0,"tabs":[
          {"kind":"terminal","cwd":"/tmp","id":\(kept)},
          {"kind":"terminal","cwd":"/tmp"},
          {"kind":"terminal","cwd":"/tmp","id":"7"},
          {"kind":"terminal","cwd":"/tmp","id":0},
          {"kind":"terminal","cwd":"/tmp","id":\(Int.max)}]},
        {"name":"b","rootPath":"/tmp","activeTab":0,"tabs":[
          {"kind":"terminal","cwd":"/tmp","id":\(kept)}]}]}
      """
    try Data(json.utf8).write(to: workspacesFile())

    let ids = WindowController().workspaces.flatMap(\.tabs).map(\.id)

    XCTAssertEqual(ids.first, kept, "使える番号は、先に並ぶタブが保つ")
    XCTAssertEqual(
      ids.dropFirst().sorted(), following, "番号が無い・読めない・重複するタブも失わず、記録の続きの番号を付ける")
  }
}
