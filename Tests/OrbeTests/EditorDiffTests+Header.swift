import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorDiffTests {

  private func key(_ path: String, _ kind: EditorDiff.Kind) -> EditorDiff.Key {
    EditorDiff.Key(root: "/r", path: path, kind: kind)
  }

  private func file(_ path: String, _ badge: GitStatus.Badge, opens: Bool) -> ScmChanges.File {
    ScmChanges.File(
      row: GitStatus.Row(path: path, originalPath: nil), badge: badge, opensAsFile: opens,
      discardMovesToTrash: false)
  }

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

  private func headerButtonFrame(
    _ control: DiffHeaderControl, in list: EditorDiffList, of key: EditorDiff.Key, width: CGFloat
  ) throws -> CGRect {
    let zone = try XCTUnwrap(list.header(of: key))
    let picture = zone.picture(width: width)
    return try XCTUnwrap(
      picture.layers.flatMap(\.layer.elements).compactMap { element -> CGRect? in
        guard case .button(let button) = element, button.id.base as? DiffHeaderControl == control
        else { return nil }
        return button.frame
      }.first)
  }
}
