import XCTest

@testable import Orbe

final class SessionStoreHomeTests: OrbeTestCase {
  private let root = "/state/home"

  func testEnsureAppendsHomeWithoutMovingActiveOrAddingTabs() {
    let a = Workspace(name: "a", rootPath: "/a")
    let b = Workspace(name: "b", rootPath: "/b")
    let store = SessionStore()
    store.load(workspaces: [a, b], activeWorkspace: 1)

    store.ensureHome(rootPath: root)

    XCTAssertEqual(store.workspaces.count, 3)
    let home = store.workspaces[2]
    XCTAssertEqual(home.name, "Home")
    XCTAssertEqual(home.rootPath, root)
    XCTAssertTrue(home.tabs.isEmpty)
    XCTAssertEqual(home.selection, .empty)
    XCTAssertEqual(store.homeWorkspaceId, home.id)
    XCTAssertTrue(store.current === b, "active は動かない")
  }

  func testEnsureKeepsThePointedWorkspaceAndRealignsItsRoot() {
    let home = Workspace(name: "notes", rootPath: "/old/state/home")
    let store = SessionStore()
    store.load(
      workspaces: [home, Workspace(name: "a", rootPath: "/a")], activeWorkspace: 1,
      homeWorkspaceId: home.id)

    store.ensureHome(rootPath: root)
    store.ensureHome(rootPath: root)

    XCTAssertEqual(store.workspaces.map(\.name), ["notes", "a"], "何度呼んでも増えない")
    XCTAssertEqual(home.rootPath, root)
    XCTAssertTrue(store.isHome(0))
    XCTAssertEqual(store.originWorkspaceIndex, 1, "起源は配列で最初の通常 workspace")
  }

  func testEnsureAppendsWhenThePointedWorkspaceIsMissing() {
    let sameRoot = Workspace(name: "same-root", rootPath: root)
    let store = SessionStore()
    store.load(workspaces: [sameRoot], activeWorkspace: 0, homeWorkspaceId: UUID())

    store.ensureHome(rootPath: root)

    XCTAssertEqual(store.workspaces.map(\.name), ["same-root", "Home"])
    XCTAssertFalse(store.isHome(0))
    XCTAssertTrue(store.isHome(1))
  }

  func testHomeCannotBeRemovedOrReRootedButCanBeRenamed() {
    let store = SessionStore()
    store.load(
      workspaces: [Workspace(name: "a", rootPath: "/a"), Workspace(name: "b", rootPath: "/b")],
      activeWorkspace: 0)
    store.ensureHome(rootPath: root)

    XCTAssertEqual(store.removalBlocker(2), .home)
    XCTAssertEqual(store.closeWorkspace(2, origin: .gesture), .invalid)
    XCTAssertFalse(store.canChangeDir(2))
    XCTAssertFalse(store.setWorkspaceDir(2, to: "/elsewhere"))
    XCTAssertEqual(store.workspaces[2].rootPath, root)
    XCTAssertTrue(store.renameWorkspace(2, to: "notes"))
    XCTAssertTrue(store.canChangeDir(0))
  }

  func testLastRegularWorkspaceCannotBeRemoved() {
    let store = SessionStore()
    store.load(
      workspaces: [Workspace(name: "a", rootPath: "/a"), Workspace(name: "b", rootPath: "/b")],
      activeWorkspace: 0)
    store.ensureHome(rootPath: root)

    XCTAssertNil(store.removalBlocker(0))
    XCTAssertEqual(store.closeWorkspace(0, origin: .gesture), .activeChanged)
    XCTAssertEqual(store.workspaces.map(\.name), ["b", "Home"])
    XCTAssertEqual(store.removalBlocker(0), .lastRegularWorkspace)
    XCTAssertEqual(store.closeWorkspace(0, origin: .gesture), .invalid)
    XCTAssertEqual(store.workspaces.map(\.name), ["b", "Home"], "消せないときは一覧を変えない")
    XCTAssertEqual(store.originWorkspaceIndex, 0)
  }

  func testCycleRunsThroughEveryTabAsOneRing() {
    let store = SessionStore()
    store.load(workspaces: [Workspace(name: "a", rootPath: "/a")], activeWorkspace: 0)
    let (first, second) = (WorkspaceTab.alone(cwd: "/tmp"), WorkspaceTab.alone(cwd: "/tmp"))
    _ = store.insertTabUnselected(first, intoWorkspaceAt: 0)
    _ = store.insertTabUnselected(second, intoWorkspaceAt: 0)
    XCTAssertEqual(store.current.selection, .tab(first), "前提: 先頭のタブを選んでいる")

    var forward: [Workspace.Selection] = []
    for _ in 0..<2 {
      store.nextSelection().map { store.recordSelection($0, inWorkspaceAt: 0) }
      forward.append(store.current.selection)
    }
    XCTAssertEqual(forward, [.tab(second), .tab(first)])
    XCTAssertEqual(store.prevSelection(), .tab(second), "先頭の前は末尾のタブ")
  }

  func testCycleWithoutTabsHasNoDestination() {
    let store = SessionStore()
    store.load(workspaces: [Workspace(name: "a", rootPath: "/a")], activeWorkspace: 0)

    XCTAssertNil(store.nextSelection())
    XCTAssertNil(store.prevSelection())
  }
}
