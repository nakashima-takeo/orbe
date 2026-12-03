import AppKit
import XCTest

@testable import Orbe

/// タブ追加メニューの提示と閉鎖、既定エージェントの書き込み先の規則。
///
/// 壊れると何が起きるか。選択が替わっても閉じないと、別のタブの連の上にメニューが残り、選んだ行が見えていない場所で開く。
/// 別のパレットへ差し替わってもモデルが残ると、後の選択の変化でその別のパレットまで閉じる。workspace に `default-agent` の
/// 上書きがあるのに global へ書くと、「既定に」を押しても実効の既定が替わらない。
///
/// 重要: 実 NSWindow に WindowController を接続するため **libghostty ランタイムを起動する**（GhosttyKit 必須）。
final class WindowControllerTabAddMenuTests: OrbeTestCase {

  private func restore(tabs: Int) throws -> WindowController {
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "main", rootPath: "/tmp", activeTab: 0,
          tabs: (0..<tabs).map { _ in TabState(cwd: "/tmp", agent: nil, explicitTitle: nil) })
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    AppStatePersistence.save(AppStateFile(preferredLanguage: "ja"))
    return WindowController()
  }

  /// 選んでいるタブがあれば開き、選んでいるタブが替わると閉じる。
  func testMenuClosesWhenTheSelectedTabChanges() throws {
    let wc = try restore(tabs: 2)
    wc.showTabAddMenu()
    XCTAssertEqual(wc.presentedOverlay, .tabAddMenu)
    XCTAssertNotNil(wc.model.tabAddMenu)

    wc.select(1)

    XCTAssertEqual(wc.presentedOverlay, .none)
    XCTAssertNil(wc.model.tabAddMenu)
  }

  /// 別のオーバーレイへ種別だけ差し替わっても、メニューのモデルは残らない（モデルがある＝メニューが前面）。
  func testSwitchingToAnotherOverlayReleasesTheMenu() throws {
    let wc = try restore(tabs: 1)
    wc.showTabAddMenu()
    wc.showHelp()
    XCTAssertEqual(wc.presentedOverlay, .help)
    XCTAssertNil(wc.model.tabAddMenu)
  }

  /// shell の行は、メニューを閉じてから同じ連の右端に素のシェルのタブを開く。
  func testShellRowOpensAPlainTabInTheSameSegment() throws {
    let wc = try restore(tabs: 1)
    wc.showTabAddMenu()
    let menu = try XCTUnwrap(wc.model.tabAddMenu)

    menu.activate(at: menu.rows.count - 1)

    XCTAssertEqual(wc.presentedOverlay, .none)
    XCTAssertEqual(wc.current.tabs.count, 2)
    XCTAssertEqual(wc.current.selectedTabIndex, 1, "新しいタブを選ぶ")
    XCTAssertEqual(SessionStore.segments(of: wc.current.tabs), [0..<2], "同じ連に入る")
  }

  /// 上書きの無い workspace では global へ書く。
  func testSetDefaultAgentWritesGlobalWithoutAWorkspaceOverride() throws {
    let wc = try restore(tabs: 1)
    wc.setDefaultAgent("codex")
    XCTAssertEqual(wc.settingsStore.global[SettingKeys.defaultAgent], "codex")
    XCTAssertNil(wc.current.settingsOverride?[SettingKeys.defaultAgent])
  }

  /// 上書きのある workspace では、その上書きへ書く（global は替えない）。
  func testSetDefaultAgentWritesTheWorkspaceOverrideWhenOneExists() throws {
    let wc = try restore(tabs: 1)
    wc.applySetting(SettingChange(SettingKeys.defaultAgent, "claude"), scope: .workspace)
    let global = wc.settingsStore.global[SettingKeys.defaultAgent]

    wc.setDefaultAgent("agy")

    XCTAssertEqual(wc.current.settingsOverride?[SettingKeys.defaultAgent], "agy")
    XCTAssertEqual(wc.settingsStore.global[SettingKeys.defaultAgent], global)
  }
}
