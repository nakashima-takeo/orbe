import SwiftUI
import XCTest

@testable import Orbe

/// タブ追加メニューの行の並びと選択、連内「＋」が加わったタブ行の幅と幾何（純関数）。
///
/// 壊れると何が起きるか。既定が先頭に来ないと ↵ がいつもの agent を開かない。選択が端で回らないと ↑ で shell へ届かない。
/// 「＋」の幅が room と連の幅に入らないと、隣の連と重なるか、並び替えのキャレットと実物が「＋」の幅だけずれる。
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

  // MARK: - 行

  /// 既定の agent が先頭、ほかは検出順、最後に shell。既定を替えて入れ直すと選択は先頭へ戻る。
  func testRowsPutTheDefaultFirstThenTheRestThenShell() {
    let menu = menu(defaultCommand: "codex")
    XCTAssertEqual(
      menu.rows, [.agent(agents[1]), .agent(agents[0]), .agent(agents[2]), .shell])
    menu.selected = 2
    menu.setAgents(agents, defaultCommand: "agy")
    XCTAssertEqual(menu.rows.first, .agent(agents[2]))
    XCTAssertEqual(menu.selected, 0, "入れ直すと選択は先頭")
  }

  /// agent が無ければ shell の行だけ。
  func testRowsAreOnlyShellWithoutAgents() {
    let menu = TabAddMenuModel(workspaceId: UUID(), tabId: 1)
    menu.setAgents([], defaultCommand: nil)
    XCTAssertEqual(menu.rows, [.shell])
  }

  /// ↑↓ は端で反対側へ回る。
  func testMoveWrapsAroundAtBothEnds() {
    let menu = menu(defaultCommand: "claude")
    menu.move(-1)
    XCTAssertEqual(menu.selected, 3, "先頭から ↑ で shell")
    menu.move(1)
    XCTAssertEqual(menu.selected, 0, "末尾から ↓ で先頭")
  }

  /// ↵ は選んでいる行を開く。agent の行は agent、shell の行は shell。
  func testActivateOpensTheSelectedRow() {
    let menu = menu(defaultCommand: "claude")
    var launched: [String] = []
    var shells = 0
    menu.onLaunch = { launched.append($0.command) }
    menu.onShell = { shells += 1 }
    menu.activate()
    menu.activate(at: 3)
    XCTAssertEqual(launched, ["claude"])
    XCTAssertEqual(shells, 1)
    XCTAssertEqual(menu.selected, 3, "行のクリックは選択もその行へ移す")
  }

  // MARK: - 連内「＋」を置く連

  /// 選んでいるタブを含む連。ボード・空・範囲外では無し。
  func testPlusSegmentFollowsTheSelectedTab() {
    let strip = TabStrip(titles: ["a", "b", "c"], segments: [0..<2, 2..<3])
    XCTAssertEqual(strip.segmentIndex(of: .tab(1)), 0)
    XCTAssertEqual(strip.segmentIndex(of: .tab(2)), 1, "1 枚の連にも出る")
    XCTAssertNil(strip.segmentIndex(of: .board))
    XCTAssertNil(strip.segmentIndex(of: .empty))
    XCTAssertNil(strip.segmentIndex(of: .tab(3)))
  }

  // MARK: - 幅と幾何

  /// 溢れたとき、room は連内「＋」と末尾のボタンの幅も引く。
  func testOverflowRoomSubtractsThePlusAndTheTrailingButton() {
    let available: CGFloat = 300
    let trailing: CGFloat = 80
    let widths = StatusTabLayout.widths(
      naturals: [100, 100, 100], segments: [0..<2, 2..<3], available: available,
      accessories: .init(plusSegment: 1, trailingWidth: trailing))
    let room = available - Chrome.tabGap * 2 - trailing - DSSegmentBar.width - DSSegmentPlus.width
    XCTAssertEqual(widths.reduce(0, +), room, accuracy: 0.5)
  }

  /// 連内「＋」は連の幅に入り、後ろの連を押し出す。セルの並びの右端は「＋」の左端。
  func testGeometryIncludesThePlusInItsSegment() {
    let bar = DSSegmentBar.width
    let plus = DSSegmentPlus.width
    let gap = Chrome.tabGap
    let geo = StatusTabLayout.geometry(
      widths: [50, 60, 70], segments: [0..<2, 2..<3], plusSegment: 0)
    XCTAssertEqual(geo.segments[0].width, bar + 110 + plus)
    XCTAssertEqual(geo.segments[0].cellsMaxX, bar + 110)
    XCTAssertEqual(geo.segments[1].x, bar + 110 + plus + gap, "後ろの連は「＋」の幅だけ右")
    XCTAssertEqual(geo.cells[2].x, bar + 110 + plus + gap)
    XCTAssertEqual(geo.segments[1].cellsMaxX, geo.segments[1].maxX, "「＋」の無い連は右端と同じ")
  }

  /// セルを連の右端へ落とすときのキャレットは、連内「＋」の上ではなくセルの並びの右端に立つ。
  func testCellCaretStopsBeforeThePlus() {
    let geo = StatusTabLayout.geometry(
      widths: [50, 60, 70], segments: [0..<2, 2..<3], plusSegment: 0)
    let session = Orbe.DragSession(
      source: .tab(0), start: .zero, geometry: geo, translation: 0, dropIndex: 2)
    XCTAssertEqual(StatusRowView.insertionCaretX(session), DSSegmentBar.width + 110 - 1)
  }
}
