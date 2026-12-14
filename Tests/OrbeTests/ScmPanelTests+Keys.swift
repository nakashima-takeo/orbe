import OrbeTestSupport
import XCTest

@testable import Orbe

/// 変更の列のキー——↑↓ は区分の見出しとファイルの行を渡り（注記の行は飛ばす。グラフは別のタブで、キーでは入らない）、
/// 動いた行を仮で開く（見出しはその区分の一覧、ファイルの行はその個別）。← はファイルの行から見出しへ、→ は見出しから最初の
/// ファイルの行へ動き、Enter は選んだ行を開いて本文へ。押し続けた ↑↓ ←→ は離すまで開かず、待っている開きは人の注意が列から
/// 移ったら捨てる。
///
/// 壊れると何が起きるか。↓ が列の末尾を越えて選択を失う・注記の行に選択が止まる。Enter で開いても焦点が列に残る。押し続けると
/// 1 行ごとに開いて選択の移動が遅れる・離しても最後の行が開かない。本文へ移った後や Enter で開いた後に、待っていた前の行が
/// 開いて入れ替わる。
extension ScmPanelTests {
  /// 開いた行と開き方。
  typealias Opened = (id: ScmRowID, opening: ScmPanel.Opening)

  /// ステージ済み s.txt、変更 a.txt（編集）・n.txt（未追跡）の出たパネル。キーの開きの窓はすぐ閉じる（押し続けている
  /// 間の待ちは窓に依らない）。開いた行を記録する。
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

  /// ↓ は未選択なら先頭（「すべての変更」）から、区分の見出しとファイルの行を順に渡り、末尾で止まる。動いた行を仮で開く。
  /// 絞り込みで一致の無い区分の注記の行は飛ばす。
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

    // 先頭の「すべての変更」で ↑ を押しても止まり、0 件時（両区分とも注記のみ）も注記を飛ばして 3 行を渡る。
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

  /// ← はファイルの行から見出しへ動いて開き、見出しと「すべての変更」では何もしない。→ は見出しから最初のファイルの行へ動いて
  /// 開き、ファイルの行と「すべての変更」では何もしない。Enter は選んだ行を開いて本文へ。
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

  /// 列で押し続けた ↓ は、押し始めの行だけをすぐ開き、押している間（キーリピート）は開かず、離したら最後の行だけを仮で開く。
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

  /// 押し続けて待っている開きは、列から焦点が外れた・Enter で開いた・パネルが隠れたら捨てる（離しても前の行が開かない）。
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

  /// 当てられないまま隠れた焦点の要求は捨てる（後で列が現れても、面の外の焦点を奪わない）。
  func testAFocusRequestLeftUnappliedIsDroppedWhenThePanelHides() throws {
    show(until: { $0.isManaged == true }, "パネル")
    panel.requestListFocus()
    panel.isShown = false
    XCTAssertFalse(panel.wantsListFocus)
  }
}
