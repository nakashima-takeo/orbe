import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// Changes の画面の本体——差分の表示が無ければ既定の一覧（「すべての変更」）を、焦点を動かさずに出して、その行を選ぶ。区分の
/// 見出しはその区分の一覧を、ファイルの行はその個別を開く。個別を開いても、保持している一覧は、それが戻り先なら保つ。区分の
/// 中身が替われば、出している一覧のファイルの列が追従し、区分を移ったファイルの個別は移った先の同じファイルの個別に替わる。
/// 変更が 1 件も無くなると、本体の差分の表示は消える。一覧の見出しのパスと個別の見出しの「一覧」で、一覧と個別を行き来する。
/// 行の無いファイルの個別は左の列で何も選ばない。区分の一覧の先頭の帯から一括操作を呼べ、入るファイルが無い一括操作は
/// 押せない姿で置く。
///
/// 壊れると何が起きるか。Changes を出しても本体が空のまま。コミットのメッセージを打ち始めたのに、自動で出した一覧が焦点を
/// 奪う。見出しを押しても一覧が出ない。個別から一覧へ戻ると位置と区画の状態が失われる（作り直される）。ステージした途端に
/// 本体の差分が消える・ステージ前の差分が残る・左の列の選択が外れる・列がスクロールして、続けて押す位置がずれる。ステージした
/// ファイルが一覧に残る。変更が無くなっても前の差分が本体に残る。一覧から個別へ入って戻ると、一覧が作り直されて位置を失う。
/// 個別でステージしてから戻ると、別の一覧へ戻るか、ステージしたファイルが一覧に残る。行の無いファイルの個別から戻れない。
/// 帯の「解除」を押しても何も起きない。「変更」が競合と中身だけ変わったサブモジュールだけのとき、帯の「ステージ」「破棄」が
/// 押せそうに見えるのに、押しても何も起きない。
extension SourceControlPaneTests {
  /// 上のバーで Changes を出すと、差分の表示が無ければ「すべての変更」の一覧が本体に出て、「すべての変更」の行が選ばれる。
  /// 自動で出した一覧は焦点を動かさない（メッセージ欄に入れた焦点はそのまま残る）。
  func testShowingChangesShowsTheDefaultListAndLeavesTheFocus() throws {
    let repo = try TempGitRepo()
    try repo.write("a.txt", "edited\n")
    try repo.write("b.txt", "new\n")
    let hosted = host(repo)
    let editor = hosted.tab.group.editor
    pumpMain(until: { editor.heldDiffList(on: .changes) != nil }, "本体に一覧が出る")
    XCTAssertEqual(editor.heldDiffList(on: .changes)?.id, .allChanges)
    XCTAssertNil(hosted.pane.diff, "個別は開かない")
    XCTAssertNil(hosted.pane.diffList?.lead, "「すべての変更」一覧の先頭には帯を置かない")
    XCTAssertEqual(
      hosted.pane.diffList?.files,
      [
        EditorDiff.Key(root: repo.root, path: "a.txt", kind: .allChanges),
        EditorDiff.Key(root: repo.root, path: "b.txt", kind: .allChanges),
      ])
    XCTAssertEqual(hosted.scm.selection, .allChanges)
    let field = try XCTUnwrap(messageField(in: hosted.pane))
    XCTAssertTrue(hosted.window.firstResponder === field, "焦点はメッセージ欄のまま")
  }

  /// ステージ済みだけがある場合も既定の一覧は「すべての変更」が出る。
  func testShowingChangesWithOnlyStagedFilesShowsAllChanges() throws {
    let repo = try TempGitRepo()
    try repo.write("a.txt", "staged\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    let hosted = host(repo)
    let editor = hosted.tab.group.editor
    pumpMain(until: { editor.heldDiffList(on: .changes) != nil }, "本体に一覧が出る")
    XCTAssertEqual(editor.heldDiffList(on: .changes)?.id, .allChanges)
    XCTAssertEqual(
      hosted.pane.diffList?.files,
      [EditorDiff.Key(root: repo.root, path: "a.txt", kind: .allChanges)])
    XCTAssertEqual(hosted.scm.selection, .allChanges)
  }

  /// 見出しを押すとその区分の一覧、ファイルの行を押すとその個別が出る。個別の間も戻り先の一覧は同じ並びのまま保たれ、見出しを
  /// 押し直すと同じ一覧が出る（作り直さない）。戻り先が別の区分の個別を開くと、保持していた一覧は手放す。
  func testHeadersOpenTheirListAndFilesKeepTheirReturnList() throws {
    let repo = try TempGitRepo()
    try repo.write("a.txt", "staged\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    try repo.write("b.txt", "new\n")
    let hosted = host(repo)
    let editor = hosted.tab.group.editor
    pumpMain(until: { editor.heldDiffList(on: .changes)?.id == .allChanges }, "前提: すべての変更の一覧")

    let stagedHeader = try XCTUnwrap(hosted.scm.layout.index[.section(.staged)])
    hosted.scm.click(stagedHeader, in: hosted.scm.layout)
    XCTAssertEqual(editor.heldDiffList(on: .changes)?.id, .section(.staged))
    let list = try XCTUnwrap(hosted.pane.diffList)

    hosted.scm.click(try row(hosted, .staged, "a.txt"), in: hosted.scm.layout)
    XCTAssertEqual(
      hosted.pane.diff?.id, EditorDiff.Key(root: repo.root, path: "a.txt", kind: .staged))
    XCTAssertTrue(editor.heldDiffList(on: .changes)?.list === list, "戻り先の一覧を保つ")

    hosted.scm.click(stagedHeader, in: hosted.scm.layout)
    XCTAssertNil(hosted.pane.diff, "個別を閉じる")
    XCTAssertTrue(hosted.pane.diffList === list, "同じ一覧が出る")

    hosted.scm.click(try row(hosted, .changes, "b.txt"), in: hosted.scm.layout)
    XCTAssertNil(editor.heldDiffList(on: .changes), "戻り先が違う個別は、前の一覧を手放す")
  }

  /// 「変更」の一覧を出している間にファイルをステージすると、一覧のファイルの列からそのファイルが抜ける。
  /// 「すべての変更」の一覧を出している間にファイルをステージしても集合が変わらなければ区画列を置き直さず、新しいファイルが増えると
  /// 区画列へ追従する。
  func testTheShownListFollowsItsSectionsFiles() throws {
    let repo = try TempGitRepo()
    try repo.write("a.txt", "edited\n")
    try repo.write("b.txt", "new\n")
    let hosted = host(repo)
    pumpMain(until: { hosted.pane.diffList?.files.count == 2 }, "前提: すべての変更に 2 ファイル")
    let allList = try XCTUnwrap(hosted.pane.diffList)
    allList.setCollapsed(true, of: allList.files[0])

    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    pumpMain(until: { hosted.scm.changes.staged.count == 1 }, "a.txt がステージ済みへ")
    XCTAssertTrue(hosted.pane.diffList === allList, "同じ一覧のまま")
    XCTAssertEqual(allList.files.map(\.path), ["a.txt", "b.txt"], "集合は変わらない")
    XCTAssertTrue(allList.isCollapsed(allList.files[0]), "区画の状態を保つ")

    try repo.write("c.txt", "more\n")
    pumpMain(until: { allList.files.map(\.path) == ["a.txt", "b.txt", "c.txt"] }, "追加に追従")

    let changesHeader = try XCTUnwrap(hosted.scm.layout.index[.section(.changes)])
    hosted.scm.click(changesHeader, in: hosted.scm.layout)
    let list = try XCTUnwrap(hosted.pane.diffList)
    XCTAssertEqual(list.files.map(\.path), ["b.txt", "c.txt"])
    XCTAssertTrue(repo.git(["add", "b.txt"]).isSuccess)
    pumpMain(until: { list.files.map(\.path) == ["c.txt"] }, "ステージしたファイルが抜ける")
    XCTAssertTrue(hosted.pane.diffList === list, "同じ一覧のまま")
  }

  /// 個別のファイルをステージすると、本体はステージ済みの同じファイルの個別に替わり、左の列はその行を選ぶ（列はスクロール
  /// しない）。変更が 1 件も無くなると本体から差分が消える。件数 0 のときは、区分見出しも「すべての変更」行も
  /// 一覧を出さず差分の表示を閉じて「変更なし」表示になる。
  func testAFileThatMovesSectionsIsFollowedAndTheBodyGoesWithTheLastChange() throws {
    let repo = try TempGitRepo()
    try repo.write("a.txt", "edited\n")
    let hosted = host(repo)
    pumpMain(until: { hosted.scm.changes.changes.count == 1 }, "前提: 変更の行")
    hosted.scm.click(try row(hosted, .changes, "a.txt"), in: hosted.scm.layout)
    XCTAssertEqual(hosted.pane.diff?.id.kind, .workingTree)
    let revealed = hosted.scm.revealVersion

    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    pumpMain(until: { hosted.pane.diff?.id.kind == .staged }, "ステージ済みの個別に替わる")
    XCTAssertEqual(hosted.pane.diff?.id.path, "a.txt")
    XCTAssertEqual(hosted.scm.selection, .file(.staged, "a.txt"))
    XCTAssertEqual(hosted.scm.revealVersion, revealed, "列はスクロールしない")

    XCTAssertTrue(repo.git(["reset", "-q", "--hard"]).isSuccess)
    pumpMain(until: { hosted.scm.count == 0 }, "変更が無くなる")
    pumpMain(until: { hosted.pane.diffList == nil }, "本体から差分が消える")

    let stagedHeader = try XCTUnwrap(hosted.scm.layout.index[.section(.staged)])
    hosted.scm.click(stagedHeader, in: hosted.scm.layout)
    XCTAssertNil(hosted.pane.diffList, "件数 0 の区分見出しは空の区分一覧を出さない")
    XCTAssertEqual(hosted.scm.selection, .section(.staged))

    // 0 件で行なし個別を開いた状態から区分見出し・「すべての変更」行を選んでも差分を閉じて「変更なし」にする。
    let clean = EditorDiff.Key(root: repo.root, path: "a.txt", kind: .workingTree)
    try hosted.tab.group.openDiff(clean)
    XCTAssertEqual(hosted.pane.diff?.id, clean, "前提: open_diff で行なし個別を開ける")
    hosted.scm.click(stagedHeader, in: hosted.scm.layout)
    XCTAssertNil(hosted.pane.diffList, "件数 0 の区分見出しは開いている個別も閉じて変更なしにする")

    try hosted.tab.group.openDiff(clean)
    let allRow = try XCTUnwrap(hosted.scm.layout.index[.allChanges])
    hosted.scm.click(allRow, in: hosted.scm.layout)
    XCTAssertNil(hosted.pane.diffList, "件数 0 の「すべての変更」も差分を閉じて変更なしにする")
    XCTAssertEqual(hosted.scm.selection, .allChanges)
  }

  /// 「すべての変更」一覧の見出しのパスを押すと、「変更」に在るファイルは作業ツリー diff、無ければステージ済み diff の個別が
  /// 出る（「すべての変更」一覧は戻り先として保つ）。個別の見出しの「一覧」を押すと同じ「すべての変更」一覧へ戻り、左の列は
  /// 「すべての変更」の行を選ぶ。
  func testThePathOpensTheFileAloneAndTheBackButtonReturnsToTheSameList() throws {
    let repo = try TempGitRepo()
    try repo.write("a.txt", "staged\n")
    try repo.write("s.txt", "only-staged\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    try repo.write("a.txt", "edited-again\n")
    let hosted = host(repo)
    pumpMain(until: { hosted.pane.diffList?.files.count == 2 }, "前提: すべての変更に 2 ファイル")
    let list = try XCTUnwrap(hosted.pane.diffList)
    let bothKey = list.files[0]
    let stagedKey = list.files[1]
    XCTAssertEqual(list.headerValue(bothKey)?.navigation, .path, "一覧のパスは押せる")

    try XCTUnwrap(list.header(of: bothKey)).zone(.pressed(DiffHeaderControl.path))
    let expectedBoth = EditorDiff.Key(root: repo.root, path: "a.txt", kind: .workingTree)
    XCTAssertEqual(hosted.pane.diff?.id, expectedBoth, "両方にあるファイルは作業ツリー diff")
    XCTAssertTrue(hosted.tab.group.editor.heldDiffList(on: .changes)?.list === list, "一覧を保つ")
    XCTAssertEqual(hosted.scm.selection, .file(.changes, "a.txt"))
    let single = try XCTUnwrap(hosted.pane.diffList)
    XCTAssertEqual(single.headerValue(expectedBoth)?.navigation, .back(.list), "個別には「一覧」が出る")

    try XCTUnwrap(single.header(of: expectedBoth)).zone(.pressed(DiffHeaderControl.back))
    XCTAssertTrue(hosted.pane.diffList === list, "同じ「すべての変更」一覧へ戻る")
    XCTAssertEqual(hosted.scm.selection, .allChanges)

    try XCTUnwrap(list.header(of: stagedKey)).zone(.pressed(DiffHeaderControl.path))
    let expectedStaged = EditorDiff.Key(root: repo.root, path: "s.txt", kind: .staged)
    XCTAssertEqual(hosted.pane.diff?.id, expectedStaged, "ステージ済みのみのファイルはステージ済み diff")
    XCTAssertEqual(hosted.scm.selection, .file(.staged, "s.txt"))
    try XCTUnwrap(hosted.pane.diffList?.header(of: expectedStaged)).zone(
      .pressed(DiffHeaderControl.back))
    XCTAssertTrue(hosted.pane.diffList === list, "同じ「すべての変更」一覧へ戻る")
    XCTAssertEqual(hosted.scm.selection, .allChanges)
  }

  /// 一覧から入った個別のファイルをステージしてから「一覧」を押すと、入ってきた一覧へ戻り、その一覧からは、ステージした
  /// ファイルの区画だけが抜けている。
  func testAfterStagingAFileEnteredFromAListTheBackButtonReturnsToThatListWithoutIt() throws {
    let repo = try TempGitRepo()
    try repo.write("a.txt", "edited\n")
    try repo.write("b.txt", "new\n")
    let hosted = host(repo)
    pumpMain(until: { hosted.pane.diffList?.files.count == 2 }, "前提: 一覧")
    hosted.scm.click(
      try XCTUnwrap(hosted.scm.layout.index[.section(.changes)]), in: hosted.scm.layout)
    let list = try XCTUnwrap(hosted.pane.diffList)
    let key = list.files[0]
    try XCTUnwrap(list.header(of: key)).zone(.pressed(DiffHeaderControl.path))
    XCTAssertEqual(hosted.pane.diff?.id, key, "前提: 「変更」一覧から a.txt の個別へ入る")

    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    pumpMain(until: { hosted.pane.diff?.id.kind == .staged }, "前提: ステージ済みの個別に替わる")
    let single = try XCTUnwrap(hosted.pane.diffList)
    try XCTUnwrap(single.header(of: single.files[0])).zone(.pressed(DiffHeaderControl.back))
    XCTAssertTrue(hosted.pane.diffList === list, "入ってきた一覧へ戻る")
    XCTAssertEqual(list.files.map(\.path), ["b.txt"], "ステージしたファイルの区画だけが抜ける")
  }

  /// 変更の無いファイルを制御 API `open_diff` の入口（`TabGroup.openDiff`）で開くと、本体はその個別になり、左の列は何も
  /// 選ばない。保持している一覧が無ければ、「一覧」は「すべての変更」一覧を出し、「すべての変更」の行を選ぶ。
  func testARowlessFileOpensAloneAndItsBackButtonShowsTheAllChangesList() throws {
    let repo = try TempGitRepo()
    try repo.write("s.txt", "staged\n")
    XCTAssertTrue(repo.git(["add", "s.txt"]).isSuccess)
    try repo.write("b.txt", "new\n")
    let hosted = host(repo)
    let editor = hosted.tab.group.editor
    pumpMain(until: { editor.heldDiffList(on: .changes)?.id == .allChanges }, "前提: 一覧")
    let stagedHeader = try XCTUnwrap(hosted.scm.layout.index[.section(.staged)])
    hosted.scm.click(stagedHeader, in: hosted.scm.layout)
    XCTAssertEqual(editor.heldDiffList(on: .changes)?.id, .section(.staged), "前提: ステージ済みの一覧")

    let key = EditorDiff.Key(root: repo.root, path: "a.txt", kind: .workingTree)
    try hosted.tab.group.openDiff(key)
    XCTAssertEqual(hosted.pane.diff?.id, key)
    XCTAssertNil(hosted.scm.selection, "行の無いファイルは左の列で選ばない")
    XCTAssertNil(editor.heldDiffList(on: .changes), "前提: 保持している一覧は無い")

    let single = try XCTUnwrap(hosted.pane.diffList)
    try XCTUnwrap(single.header(of: key)).zone(.pressed(DiffHeaderControl.back))
    XCTAssertNil(hosted.pane.diff, "個別を閉じる")
    XCTAssertEqual(editor.heldDiffList(on: .changes)?.id, .allChanges)
    XCTAssertEqual(hosted.scm.selection, .allChanges)
  }

  /// ステージ済みの一覧の先頭の帯に「すべて表示」と「解除」が出ていて、「解除」でステージ済みのファイルがすべて解除され、
  /// 空の区分になっても総件数が 1 以上なら「すべて表示」が残り、押すと「すべての変更」の一覧が出て左の列でその行が選ばれる。
  func testTheStagedBandsUnstageUnstagesEveryStagedFile() throws {
    let repo = try TempGitRepo()
    try repo.write("a.txt", "edited\n")
    try repo.write("b.txt", "new\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    let hosted = host(repo)
    let editor = hosted.tab.group.editor
    pumpMain(until: { editor.heldDiffList(on: .changes)?.id == .allChanges }, "前提: 一覧")
    hosted.scm.click(
      try XCTUnwrap(hosted.scm.layout.index[.section(.staged)]), in: hosted.scm.layout)
    XCTAssertEqual(editor.heldDiffList(on: .changes)?.id, .section(.staged))
    let lead = try XCTUnwrap(hosted.pane.diffList?.lead)
    func actions() -> [ScmListLead.Action] {
      let elements = lead.picture(width: 600).layers.flatMap { $0.layer.elements }
      return elements.compactMap { element -> (CGFloat, ScmListLead.Action)? in
        guard case .button(let button) = element, let action = button.id.base as? ScmListLead.Action
        else { return nil }
        return (button.frame.minX, action)
      }.sorted { $0.0 < $1.0 }.map(\.1)
    }
    XCTAssertEqual(
      actions(), [.showAll, .bulk(.unstageAll)], "帯の左から「すべて表示」「解除」の順で並ぶ")

    lead.zone(.pressed(ScmListLead.Action.bulk(.unstageAll)))
    pumpMain(
      until: { hosted.scm.changes.staged.isEmpty && hosted.scm.changes.changes.count == 2 },
      "ステージ済みのファイルがすべて「変更」へ移る")
    XCTAssertEqual(actions(), [.showAll], "空区分でも総件数が 1 以上なら「すべて表示」を残す")

    lead.zone(.pressed(ScmListLead.Action.showAll))
    XCTAssertEqual(hosted.pane.shownScmList, .allChanges)
    XCTAssertEqual(hosted.scm.selection, .allChanges)
  }

  /// 区分の一覧の先頭の帯の一括操作は、入るファイルが無ければ押せない姿（全体を `Opacity.disabled` に薄める）で置き、押す
  /// 場所を置かない（押しても何もしない）。「変更」が競合と中身だけ変わったサブモジュールだけなら「破棄」「ステージ」の両方、
  /// 中でコミットしたサブモジュールがあれば「ステージ」だけが押せる。総件数が 0 のときは「すべて表示」も出さない。
  func testTheBandsBulkButtonsAreDisabledWithoutFilesToTake() {
    typealias Band = (pressable: [ScmListLead.Action], alphas: [String: CGFloat])
    func band(_ entries: [String: GitStatus.Entry]) -> Band {
      let changes = ScmChanges.build(
        GitStatus(entries: entries, untrackedDirectories: [], branch: nil, stagedVersions: [:]))
      var performed: [ScmListLead.Action] = []
      let lead = ScmListLead(
        section: .changes, changes: { changes }, language: { .en },
        perform: { performed.append(.bulk($0)) }, showAll: { performed.append(.showAll) })
      let elements = lead.picture(width: 600).layers.flatMap { $0.layer.elements }
      let pressable = elements.compactMap { element -> (CGFloat, ScmListLead.Action)? in
        guard case .button(let button) = element, let action = button.id.base as? ScmListLead.Action
        else { return nil }
        return (button.frame.minX, action)
      }.sorted { $0.0 < $1.0 }.map(\.1)
      for action in pressable { lead.zone(.pressed(action)) }
      XCTAssertEqual(performed, pressable, "押す場所のあるボタンだけが操作を呼ぶ")
      var alphas: [String: CGFloat] = [:]
      for case .text(let line) in elements {
        guard let run = line.runs.first, ["Discard", "Stage"].contains(run.string) else { continue }
        alphas[run.string] = alpha(run.color)
      }
      return (pressable, alphas)
    }
    func alpha(_ color: NSColor) -> CGFloat {
      var alpha: CGFloat = 0
      NSAppearance(named: .darkAqua)?.performAsCurrentDrawingAppearance {
        alpha = color.usingColorSpace(.sRGB)?.alphaComponent ?? 0
      }
      return alpha
    }
    let conflict = GitStatus.Entry(staged: .unmerged, unstaged: .unmerged)
    let content = GitStatus.Entry(staged: nil, unstaged: .modified, unstagedSubmodule: .content)
    let moved = GitStatus.Entry(
      staged: nil, unstaged: .modified, unstagedSubmodule: .commit(dirty: false))
    let edited = GitStatus.Entry(staged: nil, unstaged: .modified)

    let discard = alpha(Theme.Color.textSecondary)
    let stage = alpha(Theme.Color.textPrimary)
    let thin = Theme.Opacity.disabled

    XCTAssertEqual(band([:]).pressable, [], "総件数 0 では「すべて表示」も出さない")
    let none = band(["c.txt": conflict, "sub": content])
    XCTAssertEqual(none.pressable, [.showAll], "競合と中身だけ変わったサブモジュールだけ")
    XCTAssertEqual(none.alphas, ["Discard": discard * thin, "Stage": stage * thin], "破棄・ステージを薄める")
    let stageOnly = band(["c.txt": conflict, "sub": moved])
    XCTAssertEqual(stageOnly.pressable, [.showAll, .bulk(.stageAll)])
    XCTAssertEqual(stageOnly.alphas, ["Discard": discard * thin, "Stage": stage])
    let both = band(["c.txt": conflict, "a.txt": edited])
    XCTAssertEqual(
      both.pressable, [.showAll, .bulk(.discardAll), .bulk(.stageAll)],
      "左から「すべて表示」「破棄」「ステージ」の順で並ぶ")
    XCTAssertEqual(both.alphas, ["Discard": discard, "Stage": stage])
  }

  /// 一覧以外（左の列のファイル行）から開いた個別は、直前に開いていた保持一覧の有無に左右されず、
  /// 「一覧」を押した時点の区分へ戻る（保持一覧が一致すれば同一インスタンスを再利用し、違えば手放して新しく開く）。
  func testSidebarFileReturnsToCurrentSectionRegardlessOfPreviousHeldList() throws {
    let repo = try TempGitRepo()
    try repo.write("a.txt", "staged\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    try repo.write("b.txt", "unstaged\n")
    let hosted = host(repo)
    let editor = hosted.tab.group.editor
    pumpMain(
      until: { hosted.scm.changes.staged.count == 1 && hosted.scm.changes.changes.count == 1 },
      "前提: 2 区分に 1 件ずつ")

    // 1. 直前に「ステージ済み」一覧を開き、キャッシュとして保持させる。
    let stagedHeader = try XCTUnwrap(hosted.scm.layout.index[.section(.staged)])
    hosted.scm.click(stagedHeader, in: hosted.scm.layout)
    let stagedList = try XCTUnwrap(hosted.pane.diffList)
    XCTAssertEqual(editor.heldDiffList(on: .changes)?.id, .section(.staged))

    // 2. 一覧の見出しパスではなく、左の列のファイル行からステージ済みの a.txt を開く。
    hosted.scm.click(try row(hosted, .staged, "a.txt"), in: hosted.scm.layout)
    XCTAssertTrue(editor.heldDiffList(on: .changes)?.list === stagedList, "一致する一覧はキャッシュとして残す")
    XCTAssertNil(editor.pinnedReturnList(on: .changes), "左の列から開いた個別は戻り先を固定しない")

    // 3. そのまま変更せず「一覧」を押せばキャッシュが再利用される。
    let firstSingle = try XCTUnwrap(hosted.pane.diffList)
    try XCTUnwrap(firstSingle.header(of: firstSingle.files[0])).zone(
      .pressed(DiffHeaderControl.back))
    XCTAssertTrue(hosted.pane.diffList === stagedList, "押した時点の区分と一致すればキャッシュを再利用する")

    // 4. 再び左の列のファイル行から開き、ステージ解除して「変更」区分へ移してから「一覧」を押す。
    hosted.scm.click(try row(hosted, .staged, "a.txt"), in: hosted.scm.layout)
    XCTAssertTrue(repo.git(["reset", "-q", "HEAD", "--", "a.txt"]).isSuccess)
    pumpMain(until: { hosted.pane.diff?.id.kind == .workingTree }, "作業ツリー diff へ追従")
    let followed = try XCTUnwrap(hosted.pane.diffList)
    try XCTUnwrap(followed.header(of: followed.files[0])).zone(.pressed(DiffHeaderControl.back))
    XCTAssertEqual(
      hosted.pane.shownScmList, .section(.changes),
      "直前の保持一覧（ステージ済み）に引きずられず、押した時点の区分（変更）へ戻る")
    XCTAssertEqual(hosted.scm.selection, .section(.changes))
  }
}
