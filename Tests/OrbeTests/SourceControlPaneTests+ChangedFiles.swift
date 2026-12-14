import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// Changes の画面の上のバーにある、今の項目のボタンと変更ファイルの一覧——左の列を閉じている間だけ、本体の diff のファイル
/// （状態の字と名前）か区分の一覧の名前のボタンが出て、押すか ⌘P で、2 区分（「ステージ済み」「変更」）の親の行とファイルの行の
/// 一覧が出る。開いたときの選択は本体の diff か一覧の行。ファイルの行を決めるとその diff が、親の行を決めるとその区分の一覧が
/// 本体に出て、一覧が閉じ、本文へフォーカスが移る。
///
/// 壊れると何が起きるか。左の列を閉じると、別のファイルの差分へ移る手段が無くなる。ボタンが本体と違うファイルを示す。
/// 左の列を開いても一覧が残る。一覧から選んでも本文にフォーカスが来ない・左の列の選択が古いまま。status が変わっても開いた
/// 一覧が古い行のまま。
extension SourceControlPaneTests {
  /// ステージ済みの追加 1 つ（src/new.swift）と、変更 2 つ（a.txt・b.txt）の場。左の列は開いていて、本体に左の列の先頭の
  /// ファイル（src/new.swift）の個別が出ている。
  private func changedFilesHost() throws -> Hosted {
    let repo = try TempGitRepo()
    try repo.write("src/new.swift", "new\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    try repo.write("a.txt", "edited\n")
    try repo.write("b.txt", "untracked\n")
    let hosted = host(repo)
    pumpMain(
      until: { hosted.scm.changes.staged.count == 1 && hosted.scm.changes.changes.count == 2 },
      "前提: 2 区分が揃う")
    hosted.scm.click(try row(hosted, .staged, "src/new.swift"), in: hosted.scm.layout)
    pumpMain(until: { hosted.pane.diff != nil }, "前提: 本体に個別が出る")
    return hosted
  }

  private func closeSidebar(_ hosted: Hosted) {
    hosted.pane.toggleSidebar()
    pumpMain(until: { hosted.pane.shell.currentItem != nil }, "左の列を閉じるとボタンが出る")
  }

  private func listKey(_ hosted: Hosted, _ chars: String) {
    hosted.pane.itemList.list.list.keyDown(with: .key(chars, []))
  }

  /// 行の列の行 `index` を押す（製品の押下と同じ入口）。
  private func click(_ hosted: Hosted, row index: Int) {
    let list = hosted.pane.itemList.list.list
    let point = NSPoint(x: 40, y: (CGFloat(index) + 0.5) * Theme.Layout.editorItemListRow)
    list.mouseDown(with: list.mouseEvent(.leftMouseDown, at: point))
  }

  private func fileRow(_ hosted: Hosted, _ index: Int) -> EditorItemListRow.File? {
    guard case .file(let file) = hosted.pane.itemList.content?.rows.row(at: index) else {
      return nil
    }
    return file
  }

  /// ボタンは、左の列を閉じている間だけ出て、本体の diff のファイルの状態の字と名前を示す。左の列を開くと消える。
  func testTheButtonShowsTheBodysDiffOnlyWhileTheSidebarIsClosed() throws {
    let hosted = try changedFilesHost()
    XCTAssertNil(hosted.pane.shell.currentItem, "左の列を開いている間は出ない")

    closeSidebar(hosted)
    guard case .diff(let subject)? = hosted.pane.shell.currentItem else {
      return XCTFail("diff のボタン")
    }
    XCTAssertEqual(subject.key, hosted.pane.diff?.id)
    let header = subject.header(scm: hosted.scm)
    XCTAssertEqual(header.name, "new.swift")
    XCTAssertEqual(header.badge, .added)

    hosted.pane.toggleSidebar()
    pumpMain(until: { hosted.pane.shell.currentItem == nil }, "左の列を開くと消える")
  }

  /// 押すと「すべての変更」と 2 区分の一覧が出て、開いたときの選択は本体の diff の行。↓ は次の区分の親の行にも止まる。行を
  /// 押すと、その diff が本体に出て、一覧が閉じ、本文へフォーカスが移り、左の列の一覧でもその行が選ばれる。
  func testTheListShowsBothSectionsAndOpensTheChosenDiff() throws {
    let hosted = try changedFilesHost()
    closeSidebar(hosted)
    hosted.pane.shell.toggleItemList()
    let itemList = hosted.pane.itemList
    XCTAssertTrue(itemList.isOpen)
    XCTAssertTrue(hosted.pane.focusIsInItemList)
    let rows = try XCTUnwrap(itemList.content?.rows)
    XCTAssertEqual(rows.count, 6)
    let language = hosted.pane.localization.language
    XCTAssertEqual(
      rows.row(at: 0), .parent(title: L10n.string(.editorScmAllChanges, language), count: 3))
    XCTAssertEqual(
      rows.row(at: 1), .parent(title: L10n.string(.editorScmStaged, language), count: 1))
    XCTAssertEqual(
      rows.row(at: 3), .parent(title: L10n.string(.editorScmChanges, language), count: 2))
    XCTAssertEqual(fileRow(hosted, 2)?.directory, "src")
    XCTAssertEqual(fileRow(hosted, 2)?.badge, .added)
    XCTAssertEqual([4, 5].compactMap { fileRow(hosted, $0)?.name }, ["a.txt", "b.txt"])
    XCTAssertEqual(
      itemList.selection, hosted.pane.diff.map { AnyHashable($0.id) }, "本体の diff の行を選ぶ")

    listKey(hosted, String(UnicodeScalar(NSEvent.SpecialKey.downArrow.rawValue)!))
    XCTAssertEqual(
      itemList.selection, AnyHashable(DiffListID.section(.changes)), "親の行に止まる")

    click(hosted, row: 5)
    let chosen = EditorDiff.Key(root: hosted.repo.root, path: "b.txt", kind: .workingTree)
    XCTAssertEqual(hosted.pane.diff?.id, chosen)
    XCTAssertFalse(itemList.isOpen)
    XCTAssertTrue(hosted.window.firstResponder === hosted.pane.focusTarget, "本文へ")
    XCTAssertEqual(hosted.scm.selection, .file(.changes, "b.txt"))
    guard case .diff(let subject)? = hosted.pane.shell.currentItem else {
      return XCTFail("ボタンは残る")
    }
    XCTAssertEqual(subject.key, chosen, "ボタンも選んだファイルを示す")
  }

  /// ⌘P はボタンを押すのと同じ。開いている間に status が変わると、一覧の行も替わる。左の列を開くと、一覧は閉じる。
  func testCommandPOpensTheListAndItFollowsTheStatus() throws {
    let hosted = try changedFilesHost()
    hosted.window.makeFirstResponder(hosted.pane.focusTarget)
    XCTAssertTrue(hosted.pane.performKeyEquivalent(with: .key("p")))
    XCTAssertFalse(hosted.pane.itemList.isOpen, "左の列を開いている間は、⌘P は働かない")

    closeSidebar(hosted)
    XCTAssertTrue(hosted.pane.performKeyEquivalent(with: .key("p")))
    XCTAssertTrue(hosted.pane.itemList.isOpen)

    try hosted.repo.write("c.txt", "more\n")
    pumpMain(until: { hosted.pane.itemList.rowCount == 7 }, "開いたままの一覧に行が増える")
    XCTAssertTrue(hosted.pane.itemList.isOpen)

    hosted.pane.toggleSidebar()
    pumpMain(until: { !hosted.pane.itemList.isOpen }, "左の列を開くと閉じる")
    XCTAssertNil(hosted.pane.shell.currentItem)
  }

  /// 親の行を押すと、その一覧（「すべての変更」または区分の一覧）が本体に出て、一覧が閉じ、本文へフォーカスが移り、左の列の一覧
  /// でも対応する行が選ばれる。ボタンは一覧の名前を示し、もう一度開くと、選択はその親の行。
  func testAParentRowShowsItsSectionsList() throws {
    let hosted = try changedFilesHost()
    closeSidebar(hosted)
    hosted.pane.shell.toggleItemList()
    let itemList = hosted.pane.itemList

    click(hosted, row: 3)
    XCTAssertNil(hosted.pane.diff)
    XCTAssertEqual(hosted.pane.shownScmList, .section(.changes))
    XCTAssertFalse(itemList.isOpen)
    XCTAssertTrue(hosted.window.firstResponder === hosted.pane.focusTarget, "本文へ")
    XCTAssertEqual(hosted.scm.selection, .section(.changes))
    XCTAssertEqual(hosted.pane.shell.currentItem, .list(.section(.changes)), "ボタンは一覧を示す")

    hosted.pane.shell.toggleItemList()
    XCTAssertEqual(itemList.selection, AnyHashable(DiffListID.section(.changes)))

    click(hosted, row: 0)
    XCTAssertNil(hosted.pane.diff)
    XCTAssertEqual(hosted.pane.shownScmList, .allChanges)
    XCTAssertFalse(itemList.isOpen)
    XCTAssertTrue(hosted.window.firstResponder === hosted.pane.focusTarget, "本文へ")
    XCTAssertEqual(hosted.scm.selection, .allChanges)
    XCTAssertEqual(hosted.pane.shell.currentItem, .list(.allChanges), "ボタンは「すべての変更」を示す")

    hosted.pane.shell.toggleItemList()
    XCTAssertEqual(itemList.selection, AnyHashable(DiffListID.allChanges))
  }

  /// 区分の一覧を表示中に変更ファイルの一覧（⌘P）を開いている状態で別戻り先の個別 diff を開いても、破棄される旧一覧からの
  /// 再入で変更ファイルの一覧が誤って閉じられない。
  func testOpeningADiffWithDifferentReturnListKeepsChangedFilesListOpen() throws {
    let hosted = try changedFilesHost()
    let stagedHeader = try XCTUnwrap(hosted.scm.layout.index[.section(.staged)])
    hosted.scm.click(stagedHeader, in: hosted.scm.layout)
    XCTAssertEqual(hosted.pane.shownScmList, .section(.staged), "前提: ステージ済みの一覧")
    closeSidebar(hosted)
    hosted.pane.shell.toggleItemList()
    XCTAssertTrue(hosted.pane.itemList.isOpen, "前提: 変更ファイルの一覧が開いている")

    let other = EditorDiff.Key(root: hosted.repo.root, path: "a.txt", kind: .workingTree)
    try hosted.pane.openDiff(other)
    XCTAssertEqual(hosted.pane.diff?.id, other, "別戻り先の個別 diff が開く")
    XCTAssertNil(hosted.tab.group.editor.heldDiffList(on: .changes), "前の保持一覧は手放す")
    XCTAssertTrue(hosted.pane.itemList.isOpen, "旧一覧の close による不整合再入で閉じない")
    XCTAssertTrue(hosted.pane.focusIsInItemList, "焦点も一覧に残る")
  }

  /// 変更 0 件時は区分見出しから空一覧を開けず、`open_diff` を開いて左の列を閉じても上のバーの項目ボタンは無効になり、
  /// 押下や ⌘P で 0 行の空ポップオーバーが開かない。変更が増えれば有効に戻って一覧が開く。
  func testZeroChangesDisablesItemButtonAndBlocksEmptyPopover() throws {
    let repo = try TempGitRepo()
    try repo.write("clean.txt", "base\n")
    XCTAssertTrue(repo.git(["add", "clean.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "base"]).isSuccess)
    let hosted = host(repo)
    pumpMain(until: { hosted.scm.rowsVersion > 0 && !hosted.scm.changesArePending }, "0 件が揃う")

    // 1. 0 件では区分見出しを押しても空の区分一覧は開かず、左の列を閉じてもボタン無し・⌘P 無反応。
    let stagedHeader = try XCTUnwrap(hosted.scm.layout.index[.section(.staged)])
    hosted.scm.click(stagedHeader, in: hosted.scm.layout)
    XCTAssertNil(hosted.pane.shownScmList, "0 件では空区分一覧を開けない")
    hosted.pane.toggleSidebar()
    XCTAssertNil(hosted.pane.shell.currentItem, "0 件で本体が空なら項目ボタンも出ない")
    hosted.window.makeFirstResponder(hosted.pane.focusTarget)
    XCTAssertTrue(hosted.pane.performKeyEquivalent(with: .key("p")))
    XCTAssertFalse(hosted.pane.itemList.isOpen, "⌘P で 0 行ポップオーバーが開かない")

    // 2. 0 件のまま open_diff で行なし個別を開くと項目ボタンは出るが無効になり、押下・⌘P とも開かない。
    let clean = EditorDiff.Key(root: repo.root, path: "clean.txt", kind: .workingTree)
    try hosted.tab.group.openDiff(clean)
    XCTAssertEqual(hosted.pane.diff?.id, clean, "open_diff 自体の表示は維持する")
    pumpMain(until: { hosted.pane.shell.currentItem != nil }, "項目ボタンが出る")
    XCTAssertFalse(hosted.pane.shell.canOpenItemList, "0 件ではボタン無効")
    hosted.pane.shell.toggleItemList()
    XCTAssertFalse(hosted.pane.itemList.isOpen, "ボタン押下で 0 行ポップオーバーが開かない")
    hosted.window.makeFirstResponder(hosted.pane.focusTarget)
    XCTAssertTrue(hosted.pane.performKeyEquivalent(with: .key("p")))
    XCTAssertFalse(hosted.pane.itemList.isOpen, "⌘P でも 0 行ポップオーバーが開かない")

    // 3. 変更が増えればボタンが有効になり一覧が開く。
    try repo.write("new.txt", "hello\n")
    pumpMain(until: { hosted.pane.shell.canOpenItemList }, "変更が増えると開けるようになる")
    hosted.pane.shell.toggleItemList()
    XCTAssertTrue(hosted.pane.itemList.isOpen)
    XCTAssertGreaterThan(hosted.pane.itemList.rowCount, 0)
  }
}
