import XCTest

@testable import Orbe

final class SessionStoreHomeTests: OrbeTestCase {
  private let root = "/state/home"

  private func ensureHome(_ store: SessionStore) {
    store.ensureHome(rootPath: root) { _ in .alone(cwd: root) }
  }

  func testEnsureAppendsHomeWithoutMovingActiveOrAddingTabs() throws {
    let a = Workspace(name: "a", rootPath: "/a")
    let b = Workspace(name: "b", rootPath: "/b")
    let store = SessionStore()
    store.load(workspaces: [a, b], activeWorkspace: 1)

    ensureHome(store)

    XCTAssertEqual(store.workspaces.count, 3)
    let home = store.workspaces[2]
    XCTAssertEqual(home.name, "Home")
    XCTAssertEqual(home.rootPath, root)
    XCTAssertTrue(home.tabs.isEmpty)
    XCTAssertEqual(store.home?.workspaceId, home.id)
    XCTAssertEqual(
      store.screen.selection(of: home), try .tab(XCTUnwrap(store.home).tab), "固定のタブを選んでいる")
    XCTAssertTrue(store.current === b, "active は動かない")
  }

  func testEnsureKeepsThePointedWorkspaceAndRealignsItsRoot() {
    let home = Workspace(name: "notes", rootPath: "/old/state/home")
    let store = SessionStore()
    store.load(
      workspaces: [home, Workspace(name: "a", rootPath: "/a")], activeWorkspace: 1,
      home: SessionStore.Home(workspaceId: home.id, tab: .alone(cwd: root)))

    ensureHome(store)
    ensureHome(store)

    XCTAssertEqual(store.workspaces.map(\.name), ["notes", "a"], "何度呼んでも増えない")
    XCTAssertEqual(home.rootPath, root)
    XCTAssertTrue(store.isHome(0))
    XCTAssertEqual(store.originWorkspaceIndex, 1, "起源は配列で最初の通常 workspace")
  }

  func testEnsureAppendsWhenThePointedWorkspaceIsMissing() {
    let sameRoot = Workspace(name: "same-root", rootPath: root)
    let store = SessionStore()
    store.load(
      workspaces: [sameRoot], activeWorkspace: 0,
      home: SessionStore.Home(workspaceId: UUID(), tab: .alone(cwd: root)))

    ensureHome(store)

    XCTAssertEqual(store.workspaces.map(\.name), ["same-root", "Home"])
    XCTAssertFalse(store.isHome(0))
    XCTAssertTrue(store.isHome(1))
  }

  func testHomeCannotBeRemovedOrReRootedButCanBeRenamed() {
    let store = SessionStore()
    store.load(
      workspaces: [Workspace(name: "a", rootPath: "/a"), Workspace(name: "b", rootPath: "/b")],
      activeWorkspace: 0)
    ensureHome(store)

    XCTAssertEqual(store.removalBlocker(2), .home)
    guard case .invalid = store.closeWorkspace(2, origin: .gesture) else {
      return XCTFail("Home は消せない")
    }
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
    ensureHome(store)

    XCTAssertNil(store.removalBlocker(0))
    guard case .activeChanged = store.closeWorkspace(0, origin: .gesture) else {
      return XCTFail("前面の workspace を消すと、前面が替わる")
    }
    XCTAssertEqual(store.workspaces.map(\.name), ["b", "Home"])
    XCTAssertEqual(store.removalBlocker(0), .lastRegularWorkspace)
    guard case .invalid = store.closeWorkspace(0, origin: .gesture) else {
      return XCTFail("最後の通常の workspace は消せない")
    }
    XCTAssertEqual(store.workspaces.map(\.name), ["b", "Home"], "消せないときは一覧を変えない")
    XCTAssertEqual(store.originWorkspaceIndex, 0)
  }

  private func homeOnly() throws -> (store: SessionStore, fixed: WorkspaceTab) {
    let store = SessionStore()
    ensureHome(store)
    return (store, try XCTUnwrap(store.home).tab)
  }

  func testClosingEveryTabOfHomeReturnsToTheFixedTab() throws {
    let (store, fixed) = try homeOnly()
    let conversation = WorkspaceTab.alone(cwd: root)
    _ = store.insertTabUnselected(conversation, intoWorkspaceAt: 0)
    XCTAssertTrue(store.recordSelection(.tab(conversation), inWorkspaceAt: 0))

    XCTAssertEqual(store.removeTab(conversation, origin: .gesture), .activeSelectionChanged)
    XCTAssertEqual(store.screen.selection(of: store.current), .tab(fixed))

    XCTAssertEqual(store.removeTab(fixed, origin: .gesture), .notFound)
    XCTAssertEqual(store.screen.selection(of: store.current), .tab(fixed))
  }

  func testCycleRunsThroughTheFixedTabAndEveryTabAsOneRing() throws {
    let (store, fixed) = try homeOnly()
    let (first, second) = (WorkspaceTab.alone(cwd: "/tmp"), WorkspaceTab.alone(cwd: "/tmp"))
    _ = store.insertTabUnselected(first, intoWorkspaceAt: 0)
    _ = store.insertTabUnselected(second, intoWorkspaceAt: 0)
    XCTAssertEqual(store.screen.selection(of: store.current), .tab(fixed), "前提: 固定のタブを選んでいる")

    var forward: [ScreenState.Selection] = []
    for _ in 0..<3 {
      store.nextSelection().map { store.recordSelection($0, inWorkspaceAt: 0) }
      forward.append(store.screen.selection(of: store.current))
    }
    XCTAssertEqual(forward, [.tab(first), .tab(second), .tab(fixed)])
    XCTAssertEqual(store.prevSelection(), .tab(second), "先頭の前は末尾のタブ")
  }

  func testCycleWithoutTabsHasNoDestination() {
    let store = SessionStore()
    store.load(workspaces: [Workspace(name: "a", rootPath: "/a")], activeWorkspace: 0)

    XCTAssertNil(store.nextSelection())
    XCTAssertNil(store.prevSelection())
  }
}
