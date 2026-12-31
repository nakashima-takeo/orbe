import OrbeTestSupport
import XCTest

@testable import Orbe

extension WindowControllerRestoreTests {
  private var recordFile: URL { TestScratch.caseDir.appendingPathComponent("tab-ids.json") }

  private func openTab(_ wc: WindowController) throws -> WorkspaceTab {
    let opened = try XCTUnwrap(wc.session.openTab(workspaceIndex: wc.activeWorkspace, cwd: "/tmp"))
    return try XCTUnwrap(wc.current.tabs.first { $0.id == opened.tabId })
  }

  private func homeTabId(_ wc: WindowController) throws -> Int {
    try XCTUnwrap(wc.store.home).tab.id
  }

  @MainActor func testNumbersOfClosedAndUnsavedTabsAreNotReusedAfterRelaunch() throws {
    let closed: Int
    let unsaved: Int
    do {
      let wc = WindowController(terminals: TabTerminalsFake())
      defer { wc.session.finalizeHarnessForTermination() }
      let tab = try openTab(wc)
      closed = tab.id
      wc.session.closeTab(tab, origin: .controlAPI)
      wc.session.flushSave()
      unsaved = try openTab(wc).id
    }

    let wc = WindowController(terminals: TabTerminalsFake())
    defer { wc.session.finalizeHarnessForTermination() }
    XCTAssertEqual(wc.current.tabs.count, 1, "前提: 閉じたタブと、保存されないままアプリが終了したタブは戻らない")
    let given = [try homeTabId(wc), try openTab(wc).id]

    XCTAssertFalse(given.contains(closed), "閉じたタブの番号は使わない")
    XCTAssertFalse(given.contains(unsaved), "保存されないままアプリが終了したタブの番号は使わない")
  }

  @MainActor func testATabSentFromHomeKeepsItsNumberAndNoLaterHomeTabTakesIt() throws {
    let sent: Int
    do {
      let wc = WindowController(terminals: TabTerminalsFake())
      defer { wc.session.finalizeHarnessForTermination() }
      sent = try homeTabId(wc)
      wc.session.advanceHomeTab()
      XCTAssertNotEqual(try homeTabId(wc), sent, "交代した固定のタブには、別の番号を付ける")
      wc.session.flushSave()
    }

    let wc = WindowController(terminals: TabTerminalsFake())
    defer { wc.session.finalizeHarnessForTermination() }
    let home = wc.workspaces[try XCTUnwrap(wc.store.homeIndex)]

    XCTAssertEqual(home.tabs.map(\.id), [sent], "並びへ移ったタブは、開き直しても同じ番号を保つ")
    XCTAssertNotEqual(try homeTabId(wc), sent, "開き直して作った固定のタブには、別の番号を付ける")
  }

  @MainActor func testNumberingContinuesFromTheHighestSavedNumberWhenTheRecordIsLostOrBehind()
    throws
  {
    for isLost in [true, false] {
      let (kept, closed) = (TestTabIds.next(), TestTabIds.next())
      var given: [Int] = []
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
        let wc = WindowController(terminals: TabTerminalsFake())
        defer { wc.session.finalizeHarnessForTermination() }
        given.append(try homeTabId(wc))
        wc.session.closeTab(
          try XCTUnwrap(wc.current.tabs.first { $0.id == closed }), origin: .controlAPI)
        wc.session.flushSave()
      }

      let wc = WindowController(terminals: TabTerminalsFake())
      defer { wc.session.finalizeHarnessForTermination() }
      given += [try homeTabId(wc), try openTab(wc).id]

      XCTAssertGreaterThan(
        try XCTUnwrap(given.min()), closed,
        "記録が\(isLost ? "失われた" : "遅れている")ときは、保存されていた最大の番号の続きから付け、そのタブを閉じた後も戻らない")
    }
  }

  @MainActor func testTabsWithoutAUsableNumberAreRestoredWithNumbersFollowingTheRecord() throws {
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

    let wc = WindowController(terminals: TabTerminalsFake())
    defer { wc.session.finalizeHarnessForTermination() }
    let ids = wc.workspaces.flatMap(\.tabs).map(\.id)

    XCTAssertEqual(ids.first, kept, "使える番号は、先に並ぶタブが保つ")
    XCTAssertEqual(
      ids.dropFirst().sorted(), following, "番号が無い・読めない・重複するタブも失わず、記録の続きの番号を付ける")
  }
}
