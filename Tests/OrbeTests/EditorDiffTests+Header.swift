import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 差分のファイルの見出し——差分の並びの区画の上端に出て、diff の面と表示できない理由の一文はその下に置く。出すもの
/// （パス・状態の字・未保存・「ファイルを開く」を押せるか・確認済み）は一覧の持ち主から導き、押すと左の列と同じ操作になる。
///
/// 壊れると何が起きるか: Files の文書の上に見出しが出る・見出しが本文の先頭の行を覆う。消したファイルで「ファイルを開く」が
/// 押せる。コメントの欄で打っている間に見出しを押すと、欄から焦点が外れて空の欄が閉じる。PR のパネルの列で選んでいる間に
/// 見出しを押すと、焦点が差分へ移り、続く ↑↓ が差分に届く。打って未保存になっても丸が出ない。
/// 外のツールがファイルを書き換えても、見出しに「ディスクが変わった」の丸が出ない。
/// 保存しても見出しの行数が前の数のまま残る。表示できない diff に行数が出る。未追跡の
/// ファイルに行数が出ない。ステージ済みの rename が全行の追加に数えられる。
extension EditorDiffTests {
  // MARK: - 見出しの値

  private func key(_ path: String, _ kind: EditorDiff.Kind) -> EditorDiff.Key {
    EditorDiff.Key(root: "/r", path: path, kind: kind)
  }

  private func file(_ path: String, _ badge: GitStatus.Badge, opens: Bool) -> ScmChanges.File {
    ScmChanges.File(
      row: GitStatus.Row(path: path, originalPath: nil), badge: badge, opensAsFile: opens,
      discardMovesToTrash: false)
  }

  /// パスは最後の `/` でフォルダとファイル名に分かれ、Changes の状態の字と「ファイルを開く」を押せるかは、その区分の行が決める。
  /// 行が無ければ状態の字を出さず、新しい側に文書を使っていれば押せる。印の丸は作業ツリー diff と「すべての変更」だけ。
  func testTheChangesHeaderComesFromTheRow() {
    let header = DiffFileHeader(
      key("Sources/App/a.swift", .workingTree),
      facts: .changes(file("Sources/App/a.swift", .untracked, opens: true), usesDocument: true),
      mark: .diskChanged)
    XCTAssertEqual(header.folder, "Sources/App/")
    XCTAssertEqual(header.name, "a.swift")
    XCTAssertEqual(header.badge, .untracked)
    XCTAssertEqual(header.mark, .diskChanged)
    XCTAssertTrue(header.canOpenFile)
    XCTAssertNil(header.viewed, "Changes に確認済みは無い")

    let allChanges = DiffFileHeader(
      key("Sources/App/a.swift", .allChanges),
      facts: .changes(file("Sources/App/a.swift", .added, opens: true), usesDocument: true),
      mark: .unsaved)
    XCTAssertEqual(allChanges.mark, .unsaved, "「すべての変更」も未保存・ディスク変更の印を出す")

    let removed = DiffFileHeader(
      key("gone.txt", .staged),
      facts: .changes(
        file("gone.txt", .modified, opens: false),
        usesDocument: false), mark: .unsaved)
    XCTAssertEqual(removed.folder, "")
    XCTAssertFalse(removed.canOpenFile, "作業ツリーにファイルとして無ければ押せない")
    XCTAssertEqual(removed.mark, .none, "ステージ済み diff に印は無い")

    let rowless = DiffFileHeader(
      key("same.txt", .workingTree), facts: .changes(nil, usesDocument: true), mark: .none)
    XCTAssertNil(rowless.badge)
    XCTAssertTrue(rowless.canOpenFile)
  }

  /// PR の状態の字は追加が A でほかは M、削除されたファイルは「ファイルを開く」を押せない。変更ファイルに無ければ確認済みの
  /// 部品を出さない。
  func testThePullRequestHeaderComesFromTheChangedFiles() {
    let pr = key("a.txt", .workingTree)
    let added = DiffFileHeader(pr, facts: .pullRequest(.added, isViewed: true), mark: .unsaved)
    XCTAssertEqual(added.badge, .added)
    XCTAssertEqual(added.viewed, true)
    XCTAssertTrue(added.canOpenFile)
    let deleted = DiffFileHeader(pr, facts: .pullRequest(.deleted, isViewed: false), mark: .none)
    XCTAssertEqual(deleted.badge, .modified)
    XCTAssertFalse(deleted.canOpenFile)
    XCTAssertEqual(added.mark, .none, "PR の diff に印は無い")
    let unknown = DiffFileHeader(pr, facts: .pullRequest(nil, isViewed: false), mark: .none)
    XCTAssertNil(unknown.viewed)
    XCTAssertNil(unknown.badge)
  }

  /// ソース管理の区分の列から、パスでファイルを引く（列はパス順——同じ階層ではファイルがフォルダより先。区分が違えば
  /// 引かない）。
  func testTheChangesListFindsAFileByPath() {
    let entries = Dictionary(
      uniqueKeysWithValues: ["b.txt", "z.txt", "a/b.txt", "a/c/d.txt"].map {
        ($0, GitStatus.Entry(staged: nil, unstaged: .modified))
      })
    let changes = ScmChanges.build(
      GitStatus(entries: entries, untrackedDirectories: [], branch: nil, stagedVersions: [:]))
    for path in ["a/b.txt", "a/c/d.txt", "b.txt", "z.txt"] {
      XCTAssertEqual(changes.file(in: .changes, path: path)?.path, path)
    }
    XCTAssertNil(changes.file(in: .changes, path: "a.txt"))
    XCTAssertNil(changes.file(in: .staged, path: "b.txt"))
  }

  // MARK: - 本体の上端

  /// 見出しは差分の本体の間だけ出て、差分の面の並びは本体いっぱいに置く。Files の文書と空の本体には出ない。
  func testTheHeaderSitsAboveTheDiffOnly() throws {
    try repo.write("a.txt", "one\nTWO\nthree\nfour\n")
    let (tab, _) = tab()
    let pane = tab.group.view.editor
    let diff = try tab.group.editor.openDiff(id("a.txt", .workingTree))
    tab.group.editor.selectScreen(.changes)
    waitRows(diff, "変更が出る") { !$0.isEmpty }
    pane.layoutSubtreeIfNeeded()
    XCTAssertEqual(pane.diffHeader?.header.name, "a.txt")
    XCTAssertEqual(try XCTUnwrap(pane.diffList).stack.view.frame, pane.bodyRect)

    tab.group.editor.selectScreen(.files)
    pane.layoutSubtreeIfNeeded()
    XCTAssertNil(pane.diffList, "空の Files")
    let document = try tab.group.editor.open(repo.url("a.txt"), as: .pinned)
    pane.layoutSubtreeIfNeeded()
    XCTAssertNil(pane.diffList, "文書")
    XCTAssertEqual(document.surface.placeView.frame.minY, pane.bodyRect.minY)
  }

  /// 打って未保存になると見出しに未保存の丸が出て、保存すると消える。
  func testTheHeaderShowsTheUnsavedDot() throws {
    try repo.write("a.txt", "one\nTWO\nthree\nfour\n")
    let (tab, window) = tab()
    let pane = tab.group.view.editor
    let diff = try tab.group.editor.openDiff(id("a.txt", .workingTree))
    tab.group.editor.selectScreen(.changes)
    waitRows(diff, "変更が出る") { !$0.isEmpty }
    let surface = try engine(diff.newSurface)
    pane.focusDiff(surface)
    XCTAssertEqual(pane.diffHeader?.header.mark, EditorItemListRow.Mark.none)
    surface.selectedRange = NSRange(location: 0, length: 0)
    surface.placeView.perform(#selector(NSResponder.insertText(_:)), with: "Z")
    pumpMain(until: { pane.diffHeader?.header.mark == .unsaved }, "未保存の丸が出る")
    XCTAssertTrue(pane.performKeyEquivalent(with: .key("s")))
    pumpMain(
      until: { pane.diffHeader?.header.mark == EditorItemListRow.Mark.none }, "保存で消える")
  }

  /// 見出しの行数は、git がディスクと index について数えた値で、状態の字が変わらない書き換え（同じファイルの保存）にも
  /// 付いてくる。
  func testTheHeaderLineCountsFollowTheDisk() throws {
    try repo.write("a.txt", "one\nTWO\nthree\nfour\nfive\n")
    let (tab, _) = tab()
    let pane = tab.group.view.editor
    let diff = try tab.group.editor.openDiff(id("a.txt", .workingTree))
    tab.group.editor.selectScreen(.changes)
    waitRows(diff, "変更が出る") { !$0.isEmpty }
    func counts() -> GitLineCounts? {
      pane.diffHeader?.lineCounts
    }
    pumpMain(until: { counts() == GitLineCounts(added: 2, deleted: 1) }, "git が数えた数")

    try repo.write("a.txt", "one\ntwo\nthree\nfour\nfive\nsix\n")
    pumpMain(
      until: { counts() == GitLineCounts(added: 2, deleted: 0) }, "書き換えた後のディスクの数")
  }

  /// 見出しの行数は、未追跡のファイルなら空と、ステージ済みの rename なら元のパスの版と、それぞれ比べた数。
  func testTheHeaderLineCountsOfAnUntrackedFileAndAStagedRename() throws {
    try repo.write("new.txt", "x\ny\n")
    XCTAssertTrue(repo.git(["mv", "a.txt", "b.txt"]).isSuccess)
    try repo.write("b.txt", "one\ntwo\nthree\nfour\nfive\n")
    XCTAssertTrue(repo.git(["add", "b.txt"]).isSuccess)
    let (tab, _) = tab()
    let pane = tab.group.view.editor
    func counts() -> GitLineCounts? {
      pane.diffHeader?.lineCounts
    }

    _ = try tab.group.editor.openDiff(id("new.txt", .workingTree))
    tab.group.editor.selectScreen(.changes)
    pumpMain(until: { counts() == GitLineCounts(added: 2, deleted: 0) }, "未追跡は空と比べる")
    let renamed = try tab.group.editor.openDiff(id("b.txt", .staged))
    pumpMain(
      until: {
        pane.diff === renamed
          && counts() == GitLineCounts(added: 1, deleted: 0)
      }, "rename は元のパスの版と比べる")
  }

  /// 表示できない diff（UTF-8 として読めない）の見出しには、git が数を返しても行数を出さない。
  func testTheHeaderHidesTheLineCountsOfAnUnavailableDiff() throws {
    try Data([0xFF, 0x0A]).write(to: repo.dir.appendingPathComponent("latin.txt"))
    let (tab, _) = tab()
    let pane = tab.group.view.editor
    let diff = try tab.group.editor.openDiff(id("latin.txt", .workingTree))
    tab.group.editor.selectScreen(.changes)
    pumpMain(until: { diff.content == .unavailable(.notText) }, "前提: 表示できない")
    pumpMain(
      until: { pane.diffHeader?.header.badge != nil && pane.scm.lineCounts(of: diff.id) != nil },
      "前提: git は数を返す")
    XCTAssertNil(pane.diffHeader?.lineCounts)
  }

  /// 未保存の文書のファイルを外のツールが書き換えると、見出しの丸は「ディスクが変わった」に替わる（未保存より優先）。上書きの
  /// 保存で消える。
  func testTheHeaderShowsTheDiskChangedDot() throws {
    try repo.write("a.txt", "one\nTWO\nthree\nfour\n")
    let (tab, window) = tab()
    let pane = tab.group.view.editor
    let diff = try tab.group.editor.openDiff(id("a.txt", .workingTree))
    tab.group.editor.selectScreen(.changes)
    waitRows(diff, "変更が出る") { !$0.isEmpty }
    let surface = try engine(diff.newSurface)
    let document = try XCTUnwrap(diff.document)
    pane.focusDiff(surface)
    surface.selectedRange = NSRange(location: 0, length: 0)
    surface.placeView.perform(#selector(NSResponder.insertText(_:)), with: "Z")
    pumpMain(until: { pane.diffHeader?.header.mark == .unsaved }, "前提: 未保存の丸")

    try repo.write("a.txt", "theirs\n")
    document.reconcileWithDisk()
    pumpMain(
      until: { pane.diffHeader?.header.mark == .diskChanged }, "ディスクが変わったの丸に替わる")
    try document.save(force: true)
    pumpMain(
      until: { pane.diffHeader?.header.mark == EditorItemListRow.Mark.none }, "上書きで消える")
  }

  /// 「ファイルを開く」は、そのファイルを普通の文書として Files の画面で開き、本文に焦点を移す。
  func testOpenFileShowsTheDocumentInFiles() throws {
    try repo.write("a.txt", "one\nTWO\nthree\nfour\n")
    let (tab, window) = tab()
    let pane = tab.group.view.editor
    let diff = try tab.group.editor.openDiff(id("a.txt", .workingTree))
    tab.group.editor.selectScreen(.changes)
    waitRows(diff, "変更が出る") { !$0.isEmpty }
    pane.headerDidPress(diff.id, .openFile)
    XCTAssertEqual(tab.group.editor.screen, .files)
    let document = try XCTUnwrap(pane.document)
    XCTAssertEqual(document.url, repo.url("a.txt").resolvingSymlinksInPath())
    XCTAssertNil(tab.group.editor.preview, "仮の文書ではない")
    pumpMain(until: { window.firstResponder === document.surface.placeView }, "本文に焦点")
  }

  /// 新しいコメントの欄に焦点があるまま見出しのチェックを押すと、確認済みが付き、焦点は欄に残る（空の欄も閉じない）。
  func testPressingTheHeaderCheckKeepsTheFocusInTheCommentField() throws {
    let (diff, tab) = try commentedTab(Remote())
    let pane = tab.group.view.editor
    guard case .pullRequest(let state) = diff.id.kind else { return XCTFail("前提: PR の diff") }
    let window = try XCTUnwrap(pane.window)
    placeOffscreen(window)
    let surface = try engine(diff.newSurface)
    let list = try XCTUnwrap(pane.diffList)
    pane.focusDiff(surface)
    let layer = try XCTUnwrap(diff.comments)
    layer.surface(surface, didMarkFrom: .document(1), to: .document(1))
    let draft = try XCTUnwrap(layer.draft(at: .at(.new, 1)))

    let body = pane.bodyRect
    let check = try headerButtonFrame(.check, in: list, of: diff.id, width: body.width)
    try click(pane, at: NSPoint(x: body.minX + check.midX, y: body.minY + check.midY))
    pumpMain(until: { state.isViewed("a.txt") }, "確認済みが付く")
    XCTAssertTrue(window.firstResponder === list.stack.responder, "焦点は差分の面の並びのまま")
    XCTAssertTrue(list.stack.keySurface === surface, "キーの行き先は面のまま")
    XCTAssertEqual(surface.primary, .field(draft.composer.field.id), "欄が主のまま")
    XCTAssertIdentical(layer.draft(at: .at(.new, 1)), draft, "空の欄は閉じない")
  }

  /// PR のパネルの列に焦点があるまま見出しのチェックを押すと、確認済みが付き、焦点は列に残る。
  func testPressingTheHeaderCheckKeepsTheFocusInThePullRequestList() throws {
    let (diff, tab) = try commentedTab(Remote())
    let pane = tab.group.view.editor
    guard case .pullRequest(let state) = diff.id.kind else { return XCTFail("前提: PR の diff") }
    let window = try XCTUnwrap(pane.window)
    placeOffscreen(window)
    let list = pane.pullRequestList.list
    pumpMain(until: { list.window != nil }, "前提: 列が窓に載る")
    window.makeFirstResponder(list)
    XCTAssertTrue(window.firstResponder === list, "前提: 列に焦点")

    let body = pane.bodyRect
    let diffList = try XCTUnwrap(pane.diffList)
    let check = try headerButtonFrame(.check, in: diffList, of: diff.id, width: body.width)
    try click(pane, at: NSPoint(x: body.minX + check.midX, y: body.minY + check.midY))
    pumpMain(until: { state.isViewed("a.txt") }, "確認済みが付く")
    XCTAssertTrue(window.firstResponder === list, "焦点は列のまま")
  }

  /// PR の見出しの絵は、個別なら左端に「概要」を置き、右側に未解決の数（0 なら出さない）・確認済み・「開く」を右端へ寄せて並べる。
  func testPullRequestHeaderDrawsBackOverviewAndRightAlignedTrailing() throws {
    let header = DiffFileHeader(
      key("Sources/a.swift", .workingTree), facts: .pullRequest(.modified, isViewed: false),
      mark: .none)
    let width: CGFloat = 900
    let single = DiffHeaderPicture.compose(
      DiffHeaderValue(
        header: header, lineCounts: GitLineCounts(added: 3, deleted: 1),
        navigation: .back(.overview), unresolvedCount: 2, isPullRequest: true, collapsed: nil,
        rulesTop: false, language: .ja),
      hovered: nil, width: width)
    let texts = single.layers.flatMap(\.layer.elements).compactMap { element -> String? in
      guard case .text(let line) = element else { return nil }
      return line.runs.map(\.string).joined()
    }
    let elements = single.layers.flatMap(\.layer.elements)
    let buttons = Dictionary(
      uniqueKeysWithValues: elements.compactMap { element -> (DiffHeaderControl, CGRect)? in
        guard case .button(let button) = element,
          let control = button.id.base as? DiffHeaderControl
        else { return nil }
        return (control, button.frame)
      })
    XCTAssertTrue(texts.contains("概要"), "PR 個別の戻りボタンは「概要」")
    XCTAssertTrue(texts.contains("未解決 2"), "未解決スレッド数を右側に表示する")
    XCTAssertTrue(texts.contains("開く"), "PR の開くボタンは「開く」")
    let open = try XCTUnwrap(buttons[.openFile])
    let viewed = try XCTUnwrap(buttons[.viewed])
    XCTAssertEqual(
      open.maxX, width - Theme.Layout.editorDiffHeaderTrailing, accuracy: 0.5, "右端へ寄せる")
    XCTAssertLessThan(viewed.maxX, open.minX, "確認済みの右に開くが並ぶ")

    let clean = DiffHeaderPicture.compose(
      DiffHeaderValue(
        header: header, lineCounts: nil, navigation: .path, unresolvedCount: 0,
        isPullRequest: true, collapsed: false, rulesTop: true, language: .ja),
      hovered: nil, width: width)
    let cleanTexts = clean.layers.flatMap(\.layer.elements).compactMap { element -> String? in
      guard case .text(let line) = element else { return nil }
      return line.runs.map(\.string).joined()
    }
    XCTAssertFalse(cleanTexts.contains { $0.contains("未解決") }, "未解決 0 件では出さない")
    let topRule = clean.layers.flatMap(\.layer.elements).contains { element in
      guard case .box(let box) = element else { return false }
      return box.frame.minY == 0 && box.frame.height == Theme.Stroke.hairline
    }
    XCTAssertTrue(topRule, "rulesTop が true なら上端に罫線を引く")
  }

  private func headerButtonFrame(
    _ control: DiffHeaderControl, in list: EditorDiffList, of key: EditorDiff.Key, width: CGFloat
  ) throws -> CGRect {
    let zone = try XCTUnwrap(list.headers[key])
    let picture = zone.picture(width: width)
    return try XCTUnwrap(
      picture.layers.flatMap(\.layer.elements).compactMap { element -> CGRect? in
        guard case .button(let button) = element, button.id.base as? DiffHeaderControl == control
        else { return nil }
        return button.frame
      }.first)
  }
}
