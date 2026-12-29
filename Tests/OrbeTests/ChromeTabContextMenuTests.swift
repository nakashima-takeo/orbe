import AppKit
import XCTest

@testable import Orbe

final class ChromeTabContextMenuTests: OrbeTestCase {

  override func setUp() {
    super.setUp()
    AppStatePersistence.save(AppStateFile(preferredLanguage: "ja"))
  }

  private func tab(_ wc: WindowController, at i: Int) -> WorkspaceTab { wc.current.tabs[i] }

  func testResetsOnlyTheTargetTabWithoutSwitchingSelection() throws {
    let wc = WindowController()
    wc.newTab()
    XCTAssertEqual(wc.current.tabs.count, 2, "前提: タブ 2 枚で末尾がアクティブ")
    let target = tab(wc, at: 0)
    let other = tab(wc, at: 1)
    setReportedState(target, "waiting")
    setReportedState(other, "working")
    let active = wc.current.selectedTab

    wc.statusModel.onResetAgentState(wc.current.tabs[0].id)

    XCTAssertEqual(target.agentState, "idle", "指されたタブは idle へ")
    XCTAssertEqual(other.agentState, "working", "他のタブは変わらない")
    XCTAssertTrue(wc.current.selectedTab === active, "アクティブタブは切り替わらない")
  }

  func testResolvesTargetTabByIdentityAfterTabsShift() throws {
    let wc = WindowController()
    wc.newTab()
    wc.newTab()
    XCTAssertEqual(wc.current.tabs.count, 3, "前提: タブ 3 枚")
    let target = tab(wc, at: 1)
    let neighbor = tab(wc, at: 2)
    setReportedState(target, "waiting")
    setReportedState(neighbor, "waiting")
    let targetId = wc.current.tabs[1].id

    wc.closeTab(wc.current.tabs[0], origin: .gesture)

    wc.statusModel.onResetAgentState(targetId)

    XCTAssertEqual(target.agentState, "idle", "位置がずれても指したタブに効く")
    XCTAssertEqual(neighbor.agentState, "waiting", "詰まった先に居るタブを巻き込まない")
  }

  func testUnknownTabIdChangesNothing() throws {
    let wc = WindowController()
    wc.newTab()
    let closedId = wc.current.tabs[0].id
    let survivor = tab(wc, at: 1)
    setReportedState(survivor, "waiting")
    wc.closeTab(wc.current.tabs[0], origin: .gesture)

    wc.statusModel.onResetAgentState(closedId)

    XCTAssertEqual(wc.current.tabs.count, 1, "タブ集合は変わらない")
    XCTAssertEqual(survivor.agentState, "waiting", "残ったタブを巻き込まない")
  }

  func testResetReprojectsTabGlyphRollupAndAttentionRows() throws {
    let wc = WindowController()
    let tab = tab(wc, at: 0)
    setReportedState(tab, "waiting", message: AgentMessage(text: "approve?", source: "tool"))
    wc.flushChrome()
    XCTAssertEqual(wc.statusModel.strip.glyphs.first, .waiting, "前提: タブに waiting グリフが出ている")
    XCTAssertEqual(wc.attentionStore.rows.map(\.state), ["waiting"], "前提: Attention 一覧に載っている")

    wc.statusModel.onResetAgentState(wc.current.tabs[0].id)
    wc.flushChrome()

    XCTAssertNil(wc.statusModel.strip.glyphs.first ?? nil, "タブグリフが消える")
    XCTAssertEqual(wc.statusModel.rollup.map(\.state), ["idle"], "横断ストリップは休止へ移る")
    XCTAssertTrue(wc.attentionStore.rows.isEmpty, "Attention 一覧から消える")
  }
}
