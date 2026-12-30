import XCTest

@testable import Orbe

final class SessionStoreScreenTests: OrbeTestCase {
  private func workspace(_ name: String, tabs count: Int) -> Workspace {
    let ws = Workspace(name: name, rootPath: "/tmp")
    ws.tabs = (0..<count).map { _ in .alone(cwd: "/tmp") }
    return ws
  }

  func testChangingWhatIsShownLeavesTheEditor() {
    let changes: [(name: String, apply: (SessionStore) -> Void)] = [
      ("同じタブを選び直す", { $0.recordSelection(.tab($0.current.tabs[0]), inWorkspaceAt: 0) }),
      ("別のタブを選ぶ", { $0.recordSelection(.tab($0.current.tabs[1]), inWorkspaceAt: 0) }),
      ("選んでいるタブを閉じる", { _ = $0.removeTab($0.current.tabs[0], origin: .process) }),
      ("workspace を切り替える", { $0.setActiveWorkspace(1) }),
      ("workspace を作る", { $0.createWorkspace(name: "new", rootPath: "/tmp") }),
      ("前面の workspace を閉じる", { _ = $0.closeWorkspace(0, origin: .controlAPI) }),
    ]
    for (name, apply) in changes {
      let store = SessionStore(workspaces: [
        workspace("front", tabs: 2), workspace("back", tabs: 1),
      ])
      store.setShowsEditor(true)
      XCTAssertTrue(store.screen.showsEditor, "前提 (\(name))")

      apply(store)

      XCTAssertFalse(store.screen.showsEditor, name)
    }
  }

  func testChangesOutsideTheShownTabKeepTheEditor() {
    let back = workspace("back", tabs: 1)
    let store = SessionStore(workspaces: [workspace("front", tabs: 2), back])
    store.setShowsEditor(true)

    store.insertTab(.alone(cwd: "/tmp"), intoWorkspaceAt: 1)
    _ = store.removeTab(back.tabs[1], origin: .process)
    _ = store.removeTab(store.current.tabs[1], origin: .process)
    _ = store.insertTabUnselected(.alone(cwd: "/tmp"), intoWorkspaceAt: 0)

    XCTAssertTrue(store.screen.showsEditor)
  }

  func testClosingAWorkspaceHandsOverItsSelectedTabAndForgetsIt() throws {
    let store = SessionStore(
      workspaces: [
        workspace("front", tabs: 1), workspace("back", tabs: 1), workspace("last", tabs: 1),
      ])
    weak var closed: WorkspaceTab?
    try autoreleasepool {
      let tab = try XCTUnwrap(store.workspaces[1].tabs.first)
      guard case .backgroundChanged(let selectedTab) = store.closeWorkspace(1, origin: .gesture)
      else { return XCTFail("背景の workspace の削除") }
      XCTAssertTrue(selectedTab === tab)
      closed = tab
    }
    XCTAssertNil(closed, "背景の workspace のタブ")

    try autoreleasepool {
      let tab = try XCTUnwrap(store.current.tabs.first)
      guard case .activeChanged(let selectedTab) = store.closeWorkspace(0, origin: .gesture)
      else { return XCTFail("前面の workspace の削除") }
      XCTAssertTrue(selectedTab === tab)
      closed = tab
    }
    XCTAssertNil(closed, "前面の workspace のタブ")
  }
}
