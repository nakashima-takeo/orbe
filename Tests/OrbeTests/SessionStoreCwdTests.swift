import XCTest

@testable import Orbe

/// SessionStore の基点 `baseDirectory(inWorkspaceAt:)` の純ドメイン契約を固定する。
///
/// 新しいタブの初期 cwd や ⌘⇧E の開く場所などは、基点で必ず確定させる。選んでいるタブの cwd
/// （currentPwd ?? initialCwd）を引き継ぎ、タブ不在（0タブ）は workspace の rootPath にフォールバックする。
/// nil を surface へ渡すと ghostty がホームへ解決してしまうため、非 Optional であること自体が契約。
final class SessionStoreCwdTests: OrbeTestCase {

  private func makeStore(rootPath: String, tabs: [TerminalTab]) -> SessionStore {
    let ws = Workspace(name: "ws", rootPath: rootPath)
    ws.tabs = tabs
    if let first = tabs.first { ws.selection = .tab(first) }
    return (SessionStore(workspaces: [ws], activeWorkspace: 0))
  }

  /// 0タブ：アクティブタブが無いので workspace の rootPath へ落ちる（ホームには落ちない）。
  func testZeroTabsFallsBackToWorkspaceRootPath() {
    let store = makeStore(rootPath: "/tmp/ws-root", tabs: [])
    XCTAssertEqual(store.baseDirectory(inWorkspaceAt: 0), "/tmp/ws-root")
  }

  /// タブ有り：アクティブタブの cwd（ここでは initialCwd）を継ぎ、rootPath は使わない。
  func testActiveTabCwdWinsOverRootPath() {
    let store = makeStore(rootPath: "/tmp/ws-root", tabs: [TerminalTab.alone(cwd: "/tmp/tab-cwd")])
    XCTAssertEqual(store.baseDirectory(inWorkspaceAt: 0), "/tmp/tab-cwd")
  }

  /// OSC 7 の報告があればそちらが勝つ（`TerminalTab.cwd` の定義）。
  func testReportedPwdWinsOverInitialCwd() {
    let tab = TerminalTab.alone(cwd: "/tmp/tab-cwd")
    tab.surface.currentPwd = "/tmp/reported"
    let store = makeStore(rootPath: "/tmp/ws-root", tabs: [tab])
    XCTAssertEqual(store.baseDirectory(inWorkspaceAt: 0), "/tmp/reported")
  }
}
