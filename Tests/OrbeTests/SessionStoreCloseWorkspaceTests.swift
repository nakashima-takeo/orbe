import XCTest

@testable import Orbe

/// SessionStore.closeWorkspace(_:origin:) の純ドメイン契約を固定する。
///
/// 契約は2つ。①アクティブ workspace を削除したら MRU（`lastUsedAt` 最大の他 workspace）を次のアクティブに
/// する（作成順の隣ではない）。②背景 workspace を削除してもアクティブ workspace の同一性は保つ。
/// 消せない workspace（Home・最後の通常 workspace）は `SessionStoreHomeTests` が持つ。
/// 併せて、アクティブ workspace の最後のタブを閉じても `removeTab` は退避せずその場で空を維持することを固定する。
/// Workspace は参照型のため、アクティブの同一性は index ではなくオブジェクト参照で照合する。
final class SessionStoreCloseWorkspaceTests: OrbeTestCase {

  /// 名前と lastUsedAt を与えて workspace を組む（closeWorkspace は tabs を触らないので空でよい）。
  private func ws(_ name: String, _ lastUsedAt: Date?) -> Workspace {
    let w = Workspace(name: name, rootPath: "/tmp")
    w.lastUsedAt = lastUsedAt
    return w
  }

  private let t1 = Date(timeIntervalSinceReferenceDate: 1_000)  // 最古
  private let t2 = Date(timeIntervalSinceReferenceDate: 2_000)  // 中間
  private let t3 = Date(timeIntervalSinceReferenceDate: 3_000)  // 最新

  // MARK: - 契約1: アクティブ削除 → MRU（作成順の隣ではない）

  /// MRU と「作成順の隣」が食い違う並びで、MRU 側が選ばれることを固定する。
  /// 作成順 [default, Alpha, Beta]、lastUsedAt は default 最新・Beta 中間・Alpha 最古。
  /// default（起源・アクティブ）を削除 → 作成順の隣なら Alpha だが、MRU は Beta。
  func testCloseActiveWorkspacePicksMRUNotArrayNeighbor() {
    let alpha = ws("Alpha", t1)
    let beta = ws("Beta", t2)
    let def = ws("default", t3)
    let store = SessionStore(workspaces: [def, alpha, beta], activeWorkspace: 0)

    XCTAssertEqual(store.closeWorkspace(0, origin: .gesture), .activeChanged)
    XCTAssertTrue(
      store.current === beta, "アクティブ削除後は MRU(lastUsedAt 最大)の Beta（作成順の隣 Alpha ではない）")
  }

  // MARK: - 契約2: 背景削除 → アクティブ不変

  /// アクティブより前の背景 workspace を削除すると、index は1つ詰めて同一アクティブを指し続ける。
  func testCloseBackgroundBeforeActiveShiftsIndexKeepsSameWorkspace() {
    let a = ws("A", t1)
    let b = ws("B", t2)
    let c = ws("C", t3)
    let store = SessionStore(workspaces: [a, b, c], activeWorkspace: 2)  // active = C

    XCTAssertEqual(
      store.closeWorkspace(0, origin: .gesture), .backgroundChanged, "背景(A・アクティブより前)の削除")
    XCTAssertTrue(store.current === c, "アクティブは同一 C を指し続ける")
    XCTAssertEqual(store.activeWorkspace, 1, "前の削除で index を 2→1 に詰める")
  }

  // MARK: - removeTab のアクティブ0タブ化はその場で空維持（退避しない）

  /// アクティブ workspace の最後のタブを閉じて 0タブ化 → 他 workspace へ退避せず、その workspace が
  /// 空のままアクティブで残る（単一/複数 workspace 問わず）。
  func testRemoveLastTabEmptiesActiveInPlace() {
    let active = ws("active", t3)
    let tab = WorkspaceTab.alone(cwd: "/tmp")
    active.tabs = [tab]
    active.selection = .tab(tab)
    let alpha = ws("Alpha", t1)  // 他 workspace があっても退避しない
    let beta = ws("Beta", t2)
    let store = SessionStore(workspaces: [active, alpha, beta], activeWorkspace: 0)

    guard case .activeSelectionChanged = store.removeTab(tab, origin: .gesture) else {
      return XCTFail("アクティブ workspace が 0タブになると選択が空へ替わる")
    }
    XCTAssertEqual(store.current.selection, .empty)
    XCTAssertTrue(store.current === active, "退避せず同一 workspace がアクティブのまま")
    XCTAssertTrue(store.current.tabs.isEmpty, "その workspace は0タブの空状態で残る")
  }

  // MARK: - removeTab は選択中タブの同一性を保つ

  /// 選択中でないタブを閉じても、選択はそれまで見ていたタブに留まる——後方のタブが消えるときも、
  /// 前方のタブが消えて index が詰まるときも（背景タブの shell exit で起きる）。index をそのまま
  /// 残すと隣のタブへ選択が飛び、見ていた端末が別のものに入れ替わる。
  /// 見ていたタブが、どちらを閉じる直前でも先頭・末尾にならない並びにしてあるので、末尾へ寄せる実装も
  /// index を据え置く実装も、どちらかの段階で落ちる。後方で閉じるのは 2 枚の連の右端なので、連の左隣へ移す規則を、閉じたタブを
  /// 選んでいないときにも適用する実装も落ちる。
  func testRemovingAnotherTabKeepsTheSelectedTab() {
    let active = ws("active", t3)
    let first = WorkspaceTab.alone(cwd: "/a")
    let viewed = WorkspaceTab.alone(cwd: "/b")
    let mid = WorkspaceTab.alone(cwd: "/d")
    let last = WorkspaceTab.alone(cwd: "/d")
    active.tabs = [first, viewed, mid, last]
    active.selection = .tab(active.tabs[1])
    let store = SessionStore(workspaces: [active], activeWorkspace: 0)

    guard case .activeSelectionUnchanged = store.removeTab(last, origin: .process) else {
      return XCTFail("後方のタブを閉じても選択は替わらない")
    }
    XCTAssertTrue(active.selectedTab === viewed, "後方が消えても見ていたタブが選択されたまま")

    guard case .activeSelectionUnchanged = store.removeTab(first, origin: .process) else {
      return XCTFail("前方のタブを閉じても選択は替わらない")
    }
    XCTAssertTrue(active.selectedTab === viewed, "前方が消えても見ていたタブが選択されたまま")
  }
}
