import XCTest

@testable import Orbe

final class SessionStoreCloseWorkspaceTests: OrbeTestCase {

  private func ws(_ name: String, _ lastUsedAt: Date?) -> Workspace {
    let w = Workspace(name: name, rootPath: "/tmp")
    w.lastUsedAt = lastUsedAt
    return w
  }

  private let t1 = Date(timeIntervalSinceReferenceDate: 1_000)
  private let t2 = Date(timeIntervalSinceReferenceDate: 2_000)
  private let t3 = Date(timeIntervalSinceReferenceDate: 3_000)

  func testCloseActiveWorkspacePicksMRUNotArrayNeighbor() {
    let alpha = ws("Alpha", t1)
    let beta = ws("Beta", t2)
    let def = ws("default", t3)
    let store = SessionStore(workspaces: [def, alpha, beta], activeWorkspace: 0)

    guard case .activeChanged = store.closeWorkspace(0, origin: .gesture) else {
      return XCTFail("前面の workspace を消すと、前面が替わる")
    }
    XCTAssertTrue(
      store.current === beta, "アクティブ削除後は MRU(lastUsedAt 最大)の Beta（作成順の隣 Alpha ではない）")
  }

  func testCloseBackgroundBeforeActiveShiftsIndexKeepsSameWorkspace() {
    let a = ws("A", t1)
    let b = ws("B", t2)
    let c = ws("C", t3)
    let store = SessionStore(workspaces: [a, b, c], activeWorkspace: 2)

    guard case .backgroundChanged = store.closeWorkspace(0, origin: .gesture) else {
      return XCTFail("背景(A・アクティブより前)の削除")
    }
    XCTAssertTrue(store.current === c, "アクティブは同一 C を指し続ける")
    XCTAssertEqual(store.activeWorkspace, 1, "前の削除で index を 2→1 に詰める")
  }

  func testRemoveLastTabEmptiesActiveInPlace() {
    let active = ws("active", t3)
    let tab = WorkspaceTab.alone(cwd: "/tmp")
    active.tabs = [tab]
    let alpha = ws("Alpha", t1)
    let beta = ws("Beta", t2)
    let store = SessionStore(workspaces: [active, alpha, beta], activeWorkspace: 0)

    guard case .activeSelectionChanged = store.removeTab(tab, origin: .gesture) else {
      return XCTFail("アクティブ workspace が 0タブになると選択が空へ替わる")
    }
    XCTAssertEqual(store.screen.selection(of: store.current), .empty)
    XCTAssertTrue(store.current === active, "退避せず同一 workspace がアクティブのまま")
    XCTAssertTrue(store.current.tabs.isEmpty, "その workspace は0タブの空状態で残る")
  }

  func testRemovingAnotherTabKeepsTheSelectedTab() {
    let active = ws("active", t3)
    let first = WorkspaceTab.alone(cwd: "/a")
    let viewed = WorkspaceTab.alone(cwd: "/b")
    let mid = WorkspaceTab.alone(cwd: "/d")
    let last = WorkspaceTab.alone(cwd: "/d")
    active.tabs = [first, viewed, mid, last]
    let store = SessionStore(
      workspaces: [active], activeWorkspace: 0, selections: [active.id: .tab(viewed)])

    guard case .activeSelectionUnchanged = store.removeTab(last, origin: .process) else {
      return XCTFail("後方のタブを閉じても選択は替わらない")
    }
    XCTAssertTrue(store.screen.selectedTab(in: active) === viewed, "後方が消えても見ていたタブが選択されたまま")

    guard case .activeSelectionUnchanged = store.removeTab(first, origin: .process) else {
      return XCTFail("前方のタブを閉じても選択は替わらない")
    }
    XCTAssertTrue(store.screen.selectedTab(in: active) === viewed, "前方が消えても見ていたタブが選択されたまま")
  }
}
