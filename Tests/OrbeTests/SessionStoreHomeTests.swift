import XCTest

@testable import Orbe

/// SessionStore が持つ「Home」の契約を固定する。起動時の保証が Home をちょうど 1 つにそろえる
/// こと、Home と最後の通常 workspace は消せず、Home はディレクトリも変えられないこと、固定のタブが必ず残ること、
/// タブの巡回。
///
/// 壊れると何が起きるか: 起動のたびに Home が増える、または既存利用者の active がずれる。
/// Home が消えたり root が専用フォルダから外れたりすると、リポジトリに属さない作業の置き場が無くなる。
/// 通常の workspace を全部消せると、⌘T 等で開くタブがリポジトリに属さない Home の root で開く。
/// 固定のタブが残らないと、会話をすべて閉じた Home が空の画面になり、次の依頼を書く場所が無くなる。
/// 巡回の環が切れると、⌘⇧] / ⌘⇧[ が端のタブで止まる。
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
    XCTAssertEqual(home.selection, try .tab(XCTUnwrap(store.home).tab), "固定のタブを選んでいる")
    XCTAssertTrue(store.current === b, "active は動かない")
  }

  /// 指している workspace があれば足さず、root だけを専用フォルダへそろえる（名前・位置は保つ）。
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

  /// 指す先が一覧に無ければ新しく足す。同じフォルダを root に持つ既存の workspace は通常のまま残す。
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
    XCTAssertEqual(store.closeWorkspace(2, origin: .gesture), .invalid)
    XCTAssertFalse(store.canChangeDir(2))
    XCTAssertFalse(store.setWorkspaceDir(2, to: "/elsewhere"))
    XCTAssertEqual(store.workspaces[2].rootPath, root)
    XCTAssertTrue(store.renameWorkspace(2, to: "notes"))
    XCTAssertTrue(store.canChangeDir(0))
  }

  /// 通常の workspace は 2 つ以上あれば消せ、1 つだけなら消せない（Home は数に入れない）。
  func testLastRegularWorkspaceCannotBeRemoved() {
    let store = SessionStore()
    store.load(
      workspaces: [Workspace(name: "a", rootPath: "/a"), Workspace(name: "b", rootPath: "/b")],
      activeWorkspace: 0)
    ensureHome(store)

    XCTAssertNil(store.removalBlocker(0))
    XCTAssertEqual(store.closeWorkspace(0, origin: .gesture), .activeChanged)
    XCTAssertEqual(store.workspaces.map(\.name), ["b", "Home"])
    XCTAssertEqual(store.removalBlocker(0), .lastRegularWorkspace)
    XCTAssertEqual(store.closeWorkspace(0, origin: .gesture), .invalid)
    XCTAssertEqual(store.workspaces.map(\.name), ["b", "Home"], "消せないときは一覧を変えない")
    XCTAssertEqual(store.originWorkspaceIndex, 0)
  }

  // MARK: - 固定のタブ

  /// Home だけを持ち、固定のタブを選んでいる store と、その固定のタブ。
  private func homeOnly() throws -> (store: SessionStore, fixed: WorkspaceTab) {
    let store = SessionStore()
    ensureHome(store)
    return (store, try XCTUnwrap(store.home).tab)
  }

  /// 並びのタブをすべて閉じても Home は空にならず、固定のタブへ戻る。固定のタブは閉じる対象にならない。
  func testClosingEveryTabOfHomeReturnsToTheFixedTab() throws {
    let (store, fixed) = try homeOnly()
    let conversation = WorkspaceTab.alone(cwd: root)
    _ = store.insertTabUnselected(conversation, intoWorkspaceAt: 0)
    XCTAssertTrue(store.recordSelection(.tab(conversation), inWorkspaceAt: 0))

    XCTAssertEqual(store.removeTab(conversation, origin: .gesture), .activeSelectionChanged)
    XCTAssertEqual(store.current.selection, .tab(fixed))

    XCTAssertEqual(store.removeTab(fixed, origin: .gesture), .notFound)
    XCTAssertEqual(store.current.selection, .tab(fixed))
  }

  // MARK: - タブの巡回

  /// ⌘⇧] / ⌘⇧[ は「固定のタブ・タブ 1 … タブ n」を 1 つの環として回る。
  func testCycleRunsThroughTheFixedTabAndEveryTabAsOneRing() throws {
    let (store, fixed) = try homeOnly()
    let (first, second) = (WorkspaceTab.alone(cwd: "/tmp"), WorkspaceTab.alone(cwd: "/tmp"))
    _ = store.insertTabUnselected(first, intoWorkspaceAt: 0)
    _ = store.insertTabUnselected(second, intoWorkspaceAt: 0)
    XCTAssertEqual(store.current.selection, .tab(fixed), "前提: 固定のタブを選んでいる")

    var forward: [Workspace.Selection] = []
    for _ in 0..<3 {
      store.nextSelection().map { store.recordSelection($0, inWorkspaceAt: 0) }
      forward.append(store.current.selection)
    }
    XCTAssertEqual(forward, [.tab(first), .tab(second), .tab(fixed)])
    XCTAssertEqual(store.prevSelection(), .tab(second), "先頭の前は末尾のタブ")
  }

  /// タブが 0 枚なら巡回先は無い。
  func testCycleWithoutTabsHasNoDestination() {
    let store = SessionStore()
    store.load(workspaces: [Workspace(name: "a", rootPath: "/a")], activeWorkspace: 0)

    XCTAssertNil(store.nextSelection())
    XCTAssertNil(store.prevSelection())
  }
}
