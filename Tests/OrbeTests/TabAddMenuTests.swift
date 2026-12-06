import XCTest

@testable import Orbe

/// タブ追加メニューの行の並びと、キーでの選択・起動の意味（`TabAddMenuModel`）。
///
/// 壊れると何が起きるか。既定が先頭に来ないと ↵ がいつもの agent を開かない。選択が端で回らないと ↑ で shell へ届かない。
/// ↵ が選んでいる行と別の行を開くと、見えている行と違うタブが開く。
@MainActor
final class TabAddMenuTests: OrbeTestCase {

  private let agents = ["claude", "codex", "agy"].map {
    ResolvedAgent(command: $0, source: .detected(path: "/usr/local/bin/\($0)"))
  }

  private func menu(defaultCommand: String?) -> TabAddMenuModel {
    let menu = TabAddMenuModel(workspaceId: UUID(), tabId: 1)
    menu.setAgents(agents, defaultCommand: defaultCommand)
    return menu
  }

  /// 既定の agent が先頭、ほかは検出順、続けて shell、最後に会話を再開。既定を替えて入れ直すと選択は先頭へ戻る。
  func testRowsPutTheDefaultFirstThenTheRestThenShell() {
    let menu = menu(defaultCommand: "codex")
    XCTAssertEqual(
      menu.rows,
      [.agent(agents[1]), .agent(agents[0]), .agent(agents[2]), .shell, .resumeSession])
    menu.select(at: 2)
    menu.setAgents(agents, defaultCommand: "agy")
    XCTAssertEqual(menu.rows.first, .agent(agents[2]))
    XCTAssertEqual(menu.selected, 0, "入れ直すと選択は先頭")
  }

  /// ↑↓ は端で反対側へ回る。
  func testMoveWrapsAroundAtBothEnds() {
    let menu = menu(defaultCommand: "claude")
    menu.move(-1)
    XCTAssertEqual(menu.selected, 3, "先頭から ↑ で shell")
    menu.move(1)
    XCTAssertEqual(menu.selected, 0, "末尾から ↓ で先頭")
  }

  /// ↵ は選んでいる行を開く。agent の行はその agent、shell の行は shell。
  func testEnterOpensTheSelectedRow() {
    let menu = menu(defaultCommand: "claude")
    var launched: [String] = []
    var shells = 0
    menu.onLaunch = { launched.append($0.command) }
    menu.onShell = { shells += 1 }

    menu.move(1)
    menu.activate()
    menu.move(-2)
    menu.activate()

    XCTAssertEqual(launched, ["codex"])
    XCTAssertEqual(shells, 1)
  }
}
