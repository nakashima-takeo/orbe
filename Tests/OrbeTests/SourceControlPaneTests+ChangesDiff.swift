import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// Changes の画面の本体——差分の表示が無ければ既定の区分の一覧を、焦点を動かさずに出して、その区分の見出しを選ぶ。区分の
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
  /// 上のバーで Changes を出すと、差分の表示が無ければ「変更」の一覧が本体に出て、「変更」の見出しが選ばれる。自動で出した
  /// 一覧は焦点を動かさない（メッセージ欄に入れた焦点はそのまま残る）。
  func testShowingChangesShowsTheDefaultListAndLeavesTheFocus() throws {
    let repo = try TempGitRepo()
    try repo.write("a.txt", "edited\n")
    try repo.write("b.txt", "new\n")
    let hosted = host(repo)
    let editor = hosted.tab.group.editor
    pumpMain(until: { editor.heldDiffList(on: .changes) != nil }, "本体に一覧が出る")
    XCTAssertEqual(editor.heldDiffList(on: .changes)?.id, .section(.changes))
    XCTAssertNil(hosted.pane.diff, "個別は開かない")
    XCTAssertEqual(
      hosted.pane.diffList?.files.map(\.path), ["a.txt", "b.txt"], "「変更」のファイルの列")
    XCTAssertEqual(hosted.scm.selection, ScmRowID(section: .changes, path: nil))
    let field = try XCTUnwrap(messageField(in: hosted.pane))
    XCTAssertTrue(hosted.window.firstResponder === field, "焦点はメッセージ欄のまま")
  }

  /// 「変更」が無くステージ済みだけなら、ステージ済みの一覧が出る。
  func testShowingChangesWithOnlyStagedFilesShowsTheStagedList() throws {
    let repo = try TempGitRepo()
    try repo.write("a.txt", "staged\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    let hosted = host(repo)
    let editor = hosted.tab.group.editor
    pumpMain(until: { editor.heldDiffList(on: .changes) != nil }, "本体に一覧が出る")
    XCTAssertEqual(editor.heldDiffList(on: .changes)?.id, .section(.staged))
    XCTAssertEqual(
      hosted.pane.diffList?.files,
      [EditorDiff.Key(root: repo.root, path: "a.txt", kind: .staged)])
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
    pumpMain(until: { editor.heldDiffList(on: .changes)?.id == .section(.changes) }, "前提: 一覧")

    let stagedHeader = try XCTUnwrap(
      hosted.scm.layout.index[ScmRowID(section: .staged, path: nil)])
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
  func testTheShownListFollowsItsSectionsFiles() throws {
    let repo = try TempGitRepo()
    try repo.write("a.txt", "edited\n")
    try repo.write("b.txt", "new\n")
    let hosted = host(repo)
    pumpMain(until: { hosted.pane.diffList?.files.count == 2 }, "前提: 「変更」の一覧に 2 ファイル")
    let list = try XCTUnwrap(hosted.pane.diffList)

    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    pumpMain(until: { list.files.map(\.path) == ["b.txt"] }, "ステージしたファイルが抜ける")
    XCTAssertTrue(hosted.pane.diffList === list, "同じ一覧のまま")
  }

  /// 個別のファイルをステージすると、本体はステージ済みの同じファイルの個別に替わり、左の列はその行を選ぶ（列はスクロール
  /// しない）。変更が 1 件も無くなると本体から差分が消える。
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
    XCTAssertEqual(hosted.scm.selection, ScmRowID(section: .staged, path: "a.txt"))
    XCTAssertEqual(hosted.scm.revealVersion, revealed, "列はスクロールしない")

    XCTAssertTrue(repo.git(["reset", "-q", "--hard"]).isSuccess)
    pumpMain(until: { hosted.scm.count == 0 }, "変更が無くなる")
    pumpMain(until: { hosted.pane.diffList == nil }, "本体から差分が消える")
  }

  /// 一覧の見出しのパスを押すとそのファイルの個別が出て（一覧は戻り先として保つ）、左の列はそのファイルの行を選ぶ。個別の
  /// 見出しの「一覧」を押すと同じ一覧が出て、左の列はその区分の見出しを選ぶ。
  func testThePathOpensTheFileAloneAndTheBackButtonReturnsToTheSameList() throws {
    let repo = try TempGitRepo()
    try repo.write("a.txt", "edited\n")
    try repo.write("b.txt", "new\n")
    let hosted = host(repo)
    pumpMain(until: { hosted.pane.diffList?.files.count == 2 }, "前提: 「変更」の一覧に 2 ファイル")
    let list = try XCTUnwrap(hosted.pane.diffList)
    let key = list.files[1]
    XCTAssertEqual(list.headerValue(key)?.navigation, .path, "一覧のパスは押せる")

    try XCTUnwrap(list.headers[key]).zone(.pressed(DiffHeaderControl.path))
    XCTAssertEqual(hosted.pane.diff?.id, key)
    XCTAssertTrue(hosted.tab.group.editor.heldDiffList(on: .changes)?.list === list, "一覧を保つ")
    XCTAssertEqual(hosted.scm.selection, ScmRowID(section: .changes, path: "b.txt"))
    let single = try XCTUnwrap(hosted.pane.diffList)
    XCTAssertEqual(single.headerValue(key)?.navigation, .back, "個別には「一覧」が出る")

    try XCTUnwrap(single.headers[key]).zone(.pressed(DiffHeaderControl.back))
    XCTAssertTrue(hosted.pane.diffList === list, "同じ一覧へ戻る")
    XCTAssertEqual(hosted.scm.selection, ScmRowID(section: .changes, path: nil))
  }

  /// 一覧から入った個別のファイルをステージしてから「一覧」を押すと、入ってきた一覧へ戻り、その一覧からは、ステージした
  /// ファイルの区画だけが抜けている。
  func testAfterStagingAFileEnteredFromAListTheBackButtonReturnsToThatListWithoutIt() throws {
    let repo = try TempGitRepo()
    try repo.write("a.txt", "edited\n")
    try repo.write("b.txt", "new\n")
    let hosted = host(repo)
    pumpMain(until: { hosted.pane.diffList?.files.count == 2 }, "前提: 「変更」の一覧に 2 ファイル")
    let list = try XCTUnwrap(hosted.pane.diffList)
    let key = list.files[0]
    try XCTUnwrap(list.headers[key]).zone(.pressed(DiffHeaderControl.path))
    XCTAssertEqual(hosted.pane.diff?.id, key, "前提: 一覧から a.txt の個別へ入る")

    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    pumpMain(until: { hosted.pane.diff?.id.kind == .staged }, "前提: ステージ済みの個別に替わる")
    let single = try XCTUnwrap(hosted.pane.diffList)
    try XCTUnwrap(single.headers[single.files[0]]).zone(.pressed(DiffHeaderControl.back))
    XCTAssertTrue(hosted.pane.diffList === list, "入ってきた一覧へ戻る")
    XCTAssertEqual(list.files.map(\.path), ["b.txt"], "ステージしたファイルの区画だけが抜ける")
  }

  /// 変更の無いファイルを制御 API `open_diff` の入口（`TabGroup.openDiff`）で開くと、本体はその個別になり、左の列は何も
  /// 選ばない。保持している一覧が無ければ、「一覧」は「変更」の区分の一覧を出し、その見出しを選ぶ。
  func testARowlessFileOpensAloneAndItsBackButtonShowsTheChangesList() throws {
    let repo = try TempGitRepo()
    try repo.write("s.txt", "staged\n")
    XCTAssertTrue(repo.git(["add", "s.txt"]).isSuccess)
    try repo.write("b.txt", "new\n")
    let hosted = host(repo)
    let editor = hosted.tab.group.editor
    pumpMain(until: { editor.heldDiffList(on: .changes)?.id == .section(.changes) }, "前提: 一覧")
    let stagedHeader = try XCTUnwrap(
      hosted.scm.layout.index[ScmRowID(section: .staged, path: nil)])
    hosted.scm.click(stagedHeader, in: hosted.scm.layout)
    XCTAssertEqual(editor.heldDiffList(on: .changes)?.id, .section(.staged), "前提: ステージ済みの一覧")

    let key = EditorDiff.Key(root: repo.root, path: "a.txt", kind: .workingTree)
    try hosted.tab.group.openDiff(key)
    XCTAssertEqual(hosted.pane.diff?.id, key)
    XCTAssertNil(hosted.scm.selection, "行の無いファイルは左の列で選ばない")
    XCTAssertNil(editor.heldDiffList(on: .changes), "前提: 保持している一覧は無い")

    let single = try XCTUnwrap(hosted.pane.diffList)
    try XCTUnwrap(single.headers[key]).zone(.pressed(DiffHeaderControl.back))
    XCTAssertNil(hosted.pane.diff, "個別を閉じる")
    XCTAssertEqual(editor.heldDiffList(on: .changes)?.id, .section(.changes))
    XCTAssertEqual(hosted.scm.selection, ScmRowID(section: .changes, path: nil))
  }

  /// ステージ済みの一覧の先頭の帯に「解除」が出ていて、押すとステージ済みのファイルがすべて解除される。
  func testTheStagedBandsUnstageUnstagesEveryStagedFile() throws {
    let repo = try TempGitRepo()
    try repo.write("a.txt", "edited\n")
    try repo.write("b.txt", "new\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    let hosted = host(repo)
    let editor = hosted.tab.group.editor
    pumpMain(until: { editor.heldDiffList(on: .changes)?.id == .section(.staged) }, "前提: 一覧")
    let lead = try XCTUnwrap(hosted.pane.diffList?.lead)
    let elements = lead.picture(width: 600).layers.flatMap { $0.layer.elements }
    let controls = elements.compactMap { (element: ZoneElement) -> ScmControl? in
      guard case .button(let button) = element else { return nil }
      return button.id.base as? ScmControl
    }
    XCTAssertEqual(controls, [.unstageAll], "帯に「解除」が出る")

    lead.zone(.pressed(ScmControl.unstageAll))
    pumpMain(
      until: { hosted.scm.changes.staged.isEmpty && hosted.scm.changes.changes.count == 2 },
      "ステージ済みのファイルがすべて「変更」へ移る")
  }

  /// 区分の一覧の先頭の帯の一括操作は、入るファイルが無ければ押せない姿（全体を `Opacity.disabled` に薄める）で置き、押す
  /// 場所を置かない（押しても何もしない）。「変更」が競合と中身だけ変わったサブモジュールだけなら「破棄」「ステージ」の両方、
  /// 中でコミットしたサブモジュールがあれば「ステージ」だけが押せる。
  func testTheBandsBulkButtonsAreDisabledWithoutFilesToTake() {
    typealias Band = (pressable: Set<ScmControl>, alphas: [String: CGFloat])
    func band(_ entries: [String: GitStatus.Entry]) -> Band {
      let changes = ScmChanges.build(
        GitStatus(entries: entries, untrackedDirectories: [], branch: nil, stagedVersions: [:]))
      var performed: [ScmControl] = []
      let lead = ScmListLead(
        section: .changes, changes: { changes }, language: { .en },
        perform: { performed.append($0) })
      let elements = lead.picture(width: 600).layers.flatMap { $0.layer.elements }
      let pressable = elements.compactMap { (element: ZoneElement) -> ScmControl? in
        guard case .button(let button) = element else { return nil }
        return button.id.base as? ScmControl
      }
      for control in pressable { lead.zone(.pressed(control)) }
      XCTAssertEqual(performed, pressable, "押す場所のあるボタンだけが一括操作を呼ぶ")
      var alphas: [String: CGFloat] = [:]
      for case .text(let line) in elements {
        guard let run = line.runs.first, ["Discard", "Stage"].contains(run.string) else { continue }
        alphas[run.string] = alpha(run.color)
      }
      return (Set(pressable), alphas)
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

    let none = band(["c.txt": conflict, "sub": content])
    XCTAssertEqual(none.pressable, [], "競合と中身だけ変わったサブモジュールだけ")
    XCTAssertEqual(none.alphas, ["Discard": discard * thin, "Stage": stage * thin], "破棄・ステージを薄める")
    let stageOnly = band(["c.txt": conflict, "sub": moved])
    XCTAssertEqual(stageOnly.pressable, [.stageAll])
    XCTAssertEqual(stageOnly.alphas, ["Discard": discard * thin, "Stage": stage])
    let both = band(["c.txt": conflict, "a.txt": edited])
    XCTAssertEqual(both.pressable, [.discardAll, .stageAll])
    XCTAssertEqual(both.alphas, ["Discard": discard, "Stage": stage])
  }
}
