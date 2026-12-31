import XCTest

@testable import Orbe

@MainActor
final class AttentionPaletteTests: OrbeTestCase {

  private func row(_ tabId: Int, at offset: TimeInterval) -> AttentionRow {
    AttentionRow(
      source: .tab(tabId), workspaceName: "ws\(tabId)", title: "tab", state: "waiting",
      message: nil, stateChangedAt: Date().addingTimeInterval(offset))
  }

  func testSelectionFollowsTabWhenRowsShift() {
    let model = AttentionPaletteModel()
    model.setRows([row(1, at: -10), row(2, at: -20)])
    model.render.selected = 1

    model.setRows([row(3, at: 0), row(1, at: -10), row(2, at: -20)])
    XCTAssertEqual(model.render.selected, 2, "選択は index でなくタブ 2 に追随する")

    var focused: AttentionRow.Source?
    model.onFocusRow = { focused = $0.source }
    model.activate()
    XCTAssertEqual(focused, .tab(2), "↵ は選んだままのタブへ飛ぶ")
  }

  func testSelectionClampsWhenSelectedTabDisappears() {
    let model = AttentionPaletteModel()
    model.setRows([row(1, at: -10), row(2, at: -20), row(3, at: -30)])
    model.render.selected = 2

    model.setRows([row(1, at: -10)])
    XCTAssertEqual(model.render.selected, 0)
  }

  func testRestoreKeepsPointerModality() {
    let model = AttentionPaletteModel()
    model.setRows([row(1, at: -10), row(2, at: -20)])
    model.render.inputModality = .pointer
    model.render.hoverSelect(1)

    model.setRows([row(3, at: 0), row(1, at: -10), row(2, at: -20)])
    XCTAssertEqual(model.render.inputModality, .pointer, "裏の差し替えで .keyboard へ戻さない")
    model.render.hoverSelect(0)
    XCTAssertEqual(model.render.selected, 0, "ホバー追従が生きたまま")
  }
}
