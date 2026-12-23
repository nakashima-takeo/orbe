import XCTest

@testable import Orbe

/// SessionStore の基点 `baseDirectory(inWorkspaceAt:)` の純ドメイン契約を固定する。
///
/// 新しいタブの初期 cwd や ⌘⇧E の開く場所などは、基点で必ず確定させる。選んでいるタブの cwd
/// （currentPwd ?? initialCwd）を引き継ぎ、タブ不在（0タブ）は workspace の rootPath にフォールバックする。
/// nil を surface へ渡すと ghostty がホームへ解決してしまうため、非 Optional であること自体が契約。
final class SessionStoreCwdTests: OrbeTestCase {

  private func makeStore(rootPath: String, tabs: [WorkspaceTab], selected: Int = 0) -> SessionStore
  {
    let ws = Workspace(name: "ws", rootPath: rootPath)
    ws.tabs = tabs
    if tabs.indices.contains(selected) { ws.selection = .tab(tabs[selected]) }
    return (SessionStore(workspaces: [ws], activeWorkspace: 0))
  }

  /// 0タブ：アクティブタブが無いので workspace の rootPath へ落ちる（ホームには落ちない）。
  func testZeroTabsFallsBackToWorkspaceRootPath() {
    let store = makeStore(rootPath: "/tmp/ws-root", tabs: [])
    XCTAssertEqual(store.baseDirectory(inWorkspaceAt: 0), "/tmp/ws-root")
  }

  /// パレットで root に打たれた `~` は、ホームに展開される。展開しないと、文字どおりの `~/…` のフォルダは開けず、タブがホームで開く。
  func testTildeTypedAsTheRootResolvesToHome() {
    let store = makeStore(rootPath: "/tmp/ws-root", tabs: [])
    store.setWorkspaceDir(0, to: "~/proj")
    XCTAssertEqual(
      store.baseDirectory(inWorkspaceAt: 0),
      FileManager.default.homeDirectoryForCurrentUser.path + "/proj")
  }

  /// タブ有り：選んでいるタブの cwd（ここでは initialCwd）を引き継ぎ、選んでいないタブの cwd も rootPath も使わない。
  func testSelectedTabCwdWinsOverOtherTabsAndRootPath() {
    let store = makeStore(
      rootPath: "/tmp/ws-root",
      tabs: [WorkspaceTab.alone(cwd: "/tmp/other"), WorkspaceTab.alone(cwd: "/tmp/tab-cwd")],
      selected: 1)
    XCTAssertEqual(store.baseDirectory(inWorkspaceAt: 0), "/tmp/tab-cwd")
  }

  /// OSC 7 の報告があればそちらが勝つ（`WorkspaceTab.cwd` の定義）。
  func testReportedPwdWinsOverInitialCwd() {
    let tab = WorkspaceTab.alone(cwd: "/tmp/tab-cwd")
    tab.surface!.currentPwd = "/tmp/reported"
    let store = makeStore(rootPath: "/tmp/ws-root", tabs: [tab])
    XCTAssertEqual(store.baseDirectory(inWorkspaceAt: 0), "/tmp/reported")
  }
}
