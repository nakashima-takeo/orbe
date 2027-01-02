import OrbeTestSupport
import XCTest

@testable import Orbe

extension ScmPanelTests {
  typealias Opened = (id: ScmRowID, opening: ScmPanel.Opening)

  private func keysPanel() throws -> () -> [Opened] {
    try repo.write("s.txt", "s\n")
    XCTAssertTrue(repo.git(["add", "s.txt"]).isSuccess)
    try repo.write("a.txt", "edited\n")
    try repo.write("n.txt", "new\n")
    show(until: { $0.changes.staged.count == 1 && $0.layout.items.count == 6 }, "すべての変更と 2 区分の行")
    panel.navigation.delay.schedule = { _, fire in fire() }
    var opened: [Opened] = []
    panel.onOpenRow = { id, opening in opened.append((id, opening)) }
    return { opened }
  }

  private func id(_ section: ScmSection, _ path: String? = nil) -> ScmRowID {
    path.map { .file(section, $0) } ?? .section(section)
  }

  func testArrowsCrossHeadersAndFilesAndPreviewTheRowsTheyReach() throws {
    let opened = try keysPanel()
    var visited: [ScmRowID?] = []
    for _ in 0..<7 {
      panel.moveSelection(by: 1, isRepeat: false, in: panel.layout)
      visited.append(panel.selection)
    }
    let rows: [ScmRowID] = [
      .allChanges, id(.staged), id(.staged, "s.txt"), id(.changes), id(.changes, "a.txt"),
      id(.changes, "n.txt"),
    ]
    XCTAssertEqual(visited, rows + [id(.changes, "n.txt")])
    XCTAssertEqual(opened().map(\.id), rows, "末尾で止まれば開かない")
    XCTAssertTrue(opened().allSatisfy { $0.opening == .browse })

    panel.setFilter("n.")
    pumpMain(
      until: { self.panel.layout.items.count == 5 }, "すべての変更・ステージ済みは注記の行・変更は n.txt だけ")
    panel.select(id(.staged))
    panel.moveSelection(by: 1, isRepeat: false, in: panel.layout)
    XCTAssertEqual(panel.selection, id(.changes), "注記の行を飛ばす")

    panel.select(.allChanges)
    panel.moveSelection(by: -1, isRepeat: false, in: panel.layout)
    XCTAssertEqual(panel.selection, .allChanges, "先頭で ↑ を押しても止まる")

    let emptyLayout = ScmLayout.build(.empty, filter: "")
    panel.select(.allChanges)
    panel.moveSelection(by: 1, isRepeat: false, in: emptyLayout)
    XCTAssertEqual(panel.selection, id(.staged))
    panel.moveSelection(by: 1, isRepeat: false, in: emptyLayout)
    XCTAssertEqual(panel.selection, id(.changes), "0 件時もステージ済みの注記を飛ばす")
    panel.moveSelection(by: 1, isRepeat: false, in: emptyLayout)
    XCTAssertEqual(panel.selection, id(.changes), "0 件時の末尾の注記の先で止まる")
    panel.moveSelection(by: -1, isRepeat: false, in: emptyLayout)
    XCTAssertEqual(panel.selection, id(.staged), "↑ でも注記を飛ばす")
    panel.moveSelection(by: -1, isRepeat: false, in: emptyLayout)
    XCTAssertEqual(panel.selection, .allChanges)
  }

  func testLeftRightAndEnterMoveBetweenAHeaderAndItsFiles() throws {
    let opened = try keysPanel()
    panel.select(.allChanges)
    panel.moveLeft(isRepeat: false)
    panel.moveRight(isRepeat: false, in: panel.layout)
    XCTAssertEqual(panel.selection, .allChanges, "「すべての変更」の ←→ は無操作")
    XCTAssertTrue(opened().isEmpty)
    panel.activateSelection()
    XCTAssertEqual(opened().last?.id, .allChanges)
    XCTAssertEqual(opened().last?.opening, .commit)

    panel.select(id(.changes, "n.txt"))
    panel.moveLeft(isRepeat: false)
    XCTAssertEqual(panel.selection, id(.changes))
    XCTAssertEqual(opened().last?.id, id(.changes))
    panel.moveLeft(isRepeat: false)
    XCTAssertEqual(opened().count, 2, "見出しの ← は何もしない")
    panel.moveRight(isRepeat: false, in: panel.layout)
    XCTAssertEqual(panel.selection, id(.changes, "a.txt"))
    XCTAssertEqual(opened().last?.opening, .browse)
    panel.moveRight(isRepeat: false, in: panel.layout)
    XCTAssertEqual(opened().count, 3, "ファイルの行の → は何もしない")

    panel.activateSelection()
    XCTAssertEqual(opened().last?.id, id(.changes, "a.txt"))
    XCTAssertEqual(opened().last?.opening, .commit, "Enter は本文へ")
    panel.select(id(.staged))
    panel.activateSelection()
    XCTAssertEqual(opened().last?.id, id(.staged))
    XCTAssertEqual(opened().last?.opening, .commit)
  }

  func testHoldingAnArrowInTheListOpensOnlyTheFirstAndTheLastFile() throws {
    let opened = try keysPanel()
    let list = ScmListSource(panel: panel)
    panel.select(id(.changes))

    list.perform(RowListKey(action: .down, isRepeat: false), in: panel.layout)
    XCTAssertEqual(opened().map(\.id), [id(.changes, "a.txt")], "押し始めはすぐ開く")
    list.perform(RowListKey(action: .down, isRepeat: true), in: panel.layout)
    XCTAssertEqual(panel.selection, id(.changes, "n.txt"))
    XCTAssertEqual(opened().count, 1, "押している間は開かない")
    list.keyDidRelease()
    XCTAssertEqual(
      opened().map(\.id), [id(.changes, "a.txt"), id(.changes, "n.txt")], "離したら最後の行")
    XCTAssertEqual(opened().last?.opening, .browse)
  }

  func testAPendingArrowOpenIsDroppedWhenAttentionLeavesTheList() throws {
    let opened = try keysPanel()
    let list = ScmListSource(panel: panel)
    let enter = RowListKey(action: .enter, isRepeat: false)
    let leaves: [(String, () -> Void)] = [
      ("列から焦点が外れた", { list.focusDidChange(false) }),
      ("Enter", { list.perform(enter, in: self.panel.layout) }),
      ("パネルが隠れた", { self.panel.isShown = false }),
    ]
    for (name, leave) in leaves {
      panel.select(id(.changes, "n.txt"))
      list.perform(RowListKey(action: .up, isRepeat: true), in: panel.layout)
      XCTAssertEqual(panel.selection, id(.changes, "a.txt"), name)
      leave()
      let count = opened().count
      list.keyDidRelease()
      XCTAssertEqual(opened().count, count, "\(name): 待っていた開きは走らない")
    }
  }

  func testAFocusRequestLeftUnappliedIsDroppedWhenThePanelHides() throws {
    show(until: { $0.opening?.repo != nil }, "パネル")
    panel.requestListFocus()
    panel.isShown = false
    XCTAssertFalse(panel.wantsListFocus)
  }
}
