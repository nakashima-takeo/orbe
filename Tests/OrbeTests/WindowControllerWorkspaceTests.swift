import AppKit
import XCTest

@testable import Orbe

/// WindowController の workspace ライフサイクル（host 側）の観測可能な契約を固定する。
///
/// 重要: TerminalTabTests と異なり、WindowController の構築は実 NSWindow に
/// SurfaceView を接続するため **libghostty ランタイムを起動する**（GhosttyKit 必須）。
/// ヘッドレスな純ロジック検証ではない。GhosttyKit が同梱された本環境でのみ走る。
///
/// 観測は主に window.title（= 現アクティブ workspace 名）で行う——切替・作成・改名・削除の結果として
/// 「どれがアクティブか」が、このライフサイクルの契約そのものだから。title で表せないもの
/// （MRU 並び・休眠 rollup）はパレットの render を読む。
final class WindowControllerWorkspaceTests: OrbeTestCase {

  /// 改名はアクティブ workspace の title に反映される（条件6 の改名・host 側）。
  func testRenameActiveWorkspaceUpdatesTitle() {
    let wc = WindowController()
    wc.createWorkspace(name: "old", rootPath: "/tmp/ws-old")
    wc.renameWorkspace(wc.activeWorkspace, to: "new")
    XCTAssertEqual(wc.window.title, "new", "アクティブ workspace の改名は title に反映")
  }

  /// 非アクティブ workspace を改名しても、改名後にそこへ切り替えると新名が見える（条件6・観測）。
  func testRenameInactiveWorkspaceIsRetained() {
    let wc = WindowController()
    wc.createWorkspace(name: "tmp", rootPath: "/tmp/ws-tmp")
    let tmp = wc.activeWorkspace
    wc.switchWorkspace(to: 0)  // default をアクティブに
    wc.renameWorkspace(tmp, to: "renamed")  // 非アクティブを改名
    XCTAssertEqual(wc.window.title, "default", "非アクティブの改名はアクティブ title を変えない")
    wc.switchWorkspace(to: tmp)
    XCTAssertEqual(wc.window.title, "renamed", "切替後に改名後の名前が見える")
  }

  /// アクティブ workspace を削除すると別 workspace に切り替わる（条件6 の削除・active ケース）。
  func testCloseActiveWorkspaceSwitchesToAnother() {
    let wc = WindowController()
    wc.createWorkspace(name: "second", rootPath: "/tmp/ws-second")
    XCTAssertEqual(wc.window.title, "second")
    wc.closeWorkspace(wc.activeWorkspace, origin: .gesture)  // アクティブ自身を削除
    XCTAssertEqual(wc.window.title, "default", "アクティブ削除後は残った workspace がアクティブ")
  }

  /// 削除した workspace だけを、1 度だけ知らせる。知らせないと、workspace の無いジョブが残り、消していないのに知らせると、ジョブと履歴を失う。
  func testOnlyARemovedWorkspaceIsReported() {
    let wc = WindowController()
    var removed: [UUID] = []
    wc.onWorkspaceRemoved = { removed.append($0) }
    wc.createWorkspace(name: "second", rootPath: "/tmp/ws-second")
    let second = wc.workspaces[wc.activeWorkspace].id

    wc.closeWorkspace(wc.activeWorkspace, origin: .gesture)
    wc.closeWorkspace(wc.activeWorkspace, origin: .gesture)  // 最後の通常 workspace は削除できない

    XCTAssertEqual(removed, [second])
  }

  // MARK: - パレットの並びと、行の詳細メニュー

  /// Home が最上段、起源 workspace（配列で最初の通常 workspace）が 2 段目に MRU より優先して固定される。
  /// Home が配列先頭にあっても起源にはならず、起源を最近使わず（最古）、他を新しく使っても 2 段目のまま。
  /// 残りは MRU（`lastUsedAt` の降順）で、`lastUsedAt` の無いものが最後。
  func testPalettePinsHomeThenOriginWorkspace() throws {
    let t1 = Date(timeIntervalSinceReferenceDate: 1_000)
    let t2 = Date(timeIntervalSinceReferenceDate: 2_000)
    let t3 = Date(timeIntervalSinceReferenceDate: 3_000)
    func state(_ name: String, _ stamp: Date?) -> WorkspaceState {
      WorkspaceState(
        name: name, rootPath: "/", activeTab: 0,
        tabs: [TabState(cwd: "/tmp", agent: nil, explicitTitle: nil)],
        lastUsedAt: stamp)
    }
    // activeWorkspace=4（newer）が復元時に now で再刻印されて最新。origin は最古 t1 だが固定で 2 段目。
    let home = WorkspaceState(name: "Home", rootPath: "/", activeTab: 0, tabs: [])
    WorkspacePersistence.save(
      WorkspacesFile(
        version: WorkspacePersistence.version, activeWorkspace: 4,
        workspaces: [
          home, state("origin", t1), state("never", nil), state("older", t2), state("newer", t3),
        ], homeWorkspaceId: home.id))

    let wc = WindowController()  // 上記をディスクから復元
    wc.showWorkspacePalette()
    let rows = try XCTUnwrap(wc.model.workspacePalette?.render.rows)
    let names = rows.dropLast().map(\.label)
    XCTAssertEqual(
      names, ["Home", "origin", "newer", "older", "never"],
      "Home → 最初の通常 workspace（最古でも固定）→ 残りは MRU（now 再刻印の newer → older → 日時の無い never）")
  }

  /// 新規の state では default（active・タブ 1 枚）と Home（0 タブ）の 2 つで起動し、パレットの行は
  /// SessionStore の判断どおりに詳細メニューを出し分ける——Home の行は改名だけ、通常が 1 つだけの default は削除なし。
  func testFreshLaunchHasDefaultAndHomeWithPaletteActionsFromTheStore() throws {
    let wc = WindowController()
    XCTAssertEqual(wc.workspaces.map(\.name), ["default", "Home"])
    XCTAssertEqual(wc.activeWorkspace, 0)
    XCTAssertEqual(wc.workspaces.map(\.tabs.count), [1, 0])

    wc.showWorkspacePalette()
    let items = try XCTUnwrap(wc.model.workspacePalette?.items)
    XCTAssertEqual(items.map(\.name), ["Home", "default"])
    XCTAssertEqual(items.map(\.canSetDir), [false, true])
    XCTAssertEqual(items.map(\.canClose), [false, false])

    wc.dismissPalette()
    wc.createWorkspace(name: "second", rootPath: "/tmp/ws-second")
    wc.showWorkspacePalette()
    let after = try XCTUnwrap(wc.model.workspacePalette?.items)
    XCTAssertEqual(
      Dictionary(uniqueKeysWithValues: after.map { ($0.name, $0.canClose) }),
      ["Home": false, "default": true, "second": true], "通常が 2 つ以上なら default も消せる")
  }
}
