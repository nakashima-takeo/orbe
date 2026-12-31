import Foundation
import XCTest

@testable import Orbe

@MainActor
final class ClosedAgentsPaletteTests: OrbeTestCase {
  private let base = Date(timeIntervalSince1970: 1_800_000_000)

  private func item(
    _ id: String, at seconds: TimeInterval, title: String? = nil
  ) -> ClosedAgentItem {
    ClosedAgentItem(
      kind: .terminal(sessionId: id, command: "claude"), cwd: "/repo", title: title,
      sentMessages: nil, titleAtClose: nil, isInWorkspaceFolder: true,
      closedAt: base.addingTimeInterval(seconds))
  }

  private func model(_ items: [ClosedAgentItem]) -> (ClosedAgentsPaletteModel, () -> [String]) {
    let m = ClosedAgentsPaletteModel(localization: LocalizationStore(language: .ja))
    var restored: [String] = []
    m.onRestore = { restored.append($0.anchorKey) }
    m.setItems(items)
    return (m, { restored })
  }

  func testEmptyShowsOneInformationRowAndEnterDoesNothing() {
    let (m, restored) = model([])
    XCTAssertEqual(m.render.rows.count, 1)
    XCTAssertFalse(m.render.rows[0].enabled)
    m.activate()
    XCTAssertEqual(restored(), [])
  }

  func testRowsAreFlatWithTitleAsLabelAndEnterRestoresOnlyTheSelectedOne() {
    let (m, restored) = model([
      item("c", at: 100, title: "release notes"),
      item("b", at: 12, title: "deploy api"), item("a", at: 10, title: "deploy web"),
    ])
    XCTAssertEqual(m.render.rows.map(\.label), ["release notes", "deploy api", "deploy web"])

    m.render.selected = 2
    m.activate()
    XCTAssertEqual(restored(), ["terminal:a"], "↵ は選んだ 1 件だけ")

    m.render.query = "deploy"
    m.render.onQueryChange()
    m.activate()
    XCTAssertEqual(restored(), ["terminal:a", "terminal:b"], "絞り込んだ後の ↵ は、残った先頭の 1 件")
  }

  func testSelectionFollowsTheSessionWhenNewerRowsArriveOrOthersLeave() {
    let (m, _) = model([item("b", at: 12), item("a", at: 10)])
    m.render.selected = 1

    m.setItems([item("z", at: 500), item("b", at: 12), item("a", at: 10)])
    XCTAssertEqual(m.render.selected, 2, "選択は index でなく sessionId に追随する")

    m.setItems([item("z", at: 500), item("a", at: 10)])
    XCTAssertEqual(m.render.selected, 1, "他の行が戻って消えても a を追える")

    m.setItems([item("z", at: 500)])
    XCTAssertEqual(m.render.selected, 0, "錨が消えたら末尾に収める")
  }

  func testEscapeDismisses() {
    let (m, _) = model([item("a", at: 10)])
    var dismissed = false
    m.onDismiss = { dismissed = true }
    m.render.onEscape()
    XCTAssertTrue(dismissed)
  }

  func testAnchorKeyAvoidsNamespaceCollisionBetweenTerminalAndHarnessWithSameUUID() {
    let shared = UUID()
    let termItem = ClosedAgentItem(
      kind: .terminal(sessionId: shared.uuidString, command: "claude"), cwd: "/repo",
      title: "端末", sentMessages: nil, titleAtClose: nil, isInWorkspaceFolder: true,
      closedAt: base.addingTimeInterval(20))
    let harnessItem = ClosedAgentItem(
      kind: .harness(conversationId: shared, rootKind: .claude), cwd: "/repo",
      title: "ハーネス会話", sentMessages: nil, titleAtClose: nil, isInWorkspaceFolder: true,
      closedAt: base.addingTimeInterval(10))

    let (m, restored) = model([termItem, harnessItem])
    m.render.selected = 1
    m.setItems([item("newer", at: 30), termItem, harnessItem])
    XCTAssertEqual(m.render.selected, 2, "同一 UUID でも terminal 側へ吸い込まれず harness 側を追跡する")

    m.activate()
    XCTAssertEqual(restored(), ["harness:\(shared.uuidString)"])
  }
}
