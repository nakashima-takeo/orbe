import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

@MainActor
final class EditorDiffTests: OrbeTestCase {
  var repo: TempGitRepo!

  override func setUpWithError() throws {
    try XCTSkipIf(RenderThread.device == nil, "Metal の装置が無い環境では面を作らない")
    repo = try TempGitRepo()
    try repo.write("a.txt", "one\ntwo\nthree\nfour\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "four lines"]).isSuccess)
  }

  func testAWorkingTreeDiffShowsTheIndexAgainstTheDocument() throws {
    try repo.write("a.txt", "one\nTWO\nthree\nfour\nfive\n")
    let (tab, _) = tab()
    let pane = tab.faces.view.editor
    let document = try tab.faces.editor.open(repo.url("a.txt"), as: .pinned)
    let diff = try tab.faces.editor.openDiff(id("a.txt", .workingTree))
    XCTAssertTrue(diff.document === document, "開いている文書と同じ文書")
    XCTAssertTrue(pane.diff === diff, "本体は diff")
    waitRows(diff, "並びが届く") { !$0.isEmpty }
    XCTAssertEqual(diff.old?.text.contiguousUnits().count, "one\ntwo\nthree\nfour\n".utf16.count)
    let surface = try engine(diff.newSurface)
    XCTAssertTrue(surface === document.surface as? MetalTextSurface)
    XCTAssertEqual(removedLines(surface.rows), [1], "削除行は古い側の行 2 を指す")
    XCTAssertEqual(surface.rows.boundaries, [1])
    XCTAssertEqual(surface.rows.style(ofLine: 1), DiffStyle.added)
    XCTAssertNil(surface.rows.style(ofLine: 2))
    XCTAssertEqual(surface.rows.style(ofLine: 4), DiffStyle.added)
    XCTAssertEqual(surface.presentation, Self.banded(DiffStyle.changesInline, Self.labeledBand))
    XCTAssertTrue(pane.focusTarget === pane.diffList?.stack.responder, "焦点の行き先は差分の面の並び")
    XCTAssertTrue(pane.diffList?.stack.keySurface === surface, "キーの行き先は diff の面")
    XCTAssertEqual(
      tab.faces.editor.documents.map(\.url.lastPathComponent), ["a.txt"],
      "diff は開いている文書の列に入らない")

    XCTAssertTrue(
      try tab.faces.editor.openDiff(id("a.txt", .workingTree)) === diff, "開き直さない")

    tab.faces.editor.show(document)
    XCTAssertTrue(pane.document === document)
    XCTAssertTrue(surface.rows.isEmpty, "文書の本体ではコードの見え方")
    XCTAssertEqual(surface.presentation, pane.documentLook.presentation)
  }

  func testADiffShowsDistantChangesLineByLineBeyondTheGutterLimit() throws {
    var lines = (0..<(LineDiff.maximumComparedLines + 200)).map { "line \($0)" }
    try repo.write("long.txt", lines.joined(separator: "\n") + "\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "long"]).isSuccess)
    lines[0] = "changed first"
    lines[lines.count - 1] = "changed last"
    try repo.write("long.txt", lines.joined(separator: "\n") + "\n")
    let (tab, _) = tab()
    let document = try tab.faces.editor.open(repo.url("long.txt"), as: .pinned)
    let diff = try tab.faces.editor.openDiff(id("long.txt", .workingTree))
    waitRows(diff, "離れた 2 か所だけが変更") { self.removedLines($0) == [0, lines.count - 1] }

    tab.faces.editor.show(document)
    pumpMain(until: { document.hunksAreCurrent && document.hunks.count == 1 }, "ガターは 1 つの区間")
  }

  func testTheFocusMovesToTheDiffSurfaceWhenItArrives() throws {
    try repo.write("a.txt", "changed\n")
    let (tab, window) = tab()
    let pane = tab.faces.view.editor
    window.makeFirstResponder(pane)
    let diff = try tab.faces.editor.openDiff(id("a.txt", .workingTree))
    waitRows(diff, "並びが届く") { !$0.isEmpty }
    pumpMain(
      until: {
        window.firstResponder === pane.diffList?.stack.responder
          && pane.diffList?.stack.keySurface === diff.newSurface
      }, "焦点は差分の面の並びへ移り、キーの行き先は面")
  }

  func testOneSidedWorkingTreeDiffs() throws {
    try repo.write("new.txt", "x\ny\n")
    let (tab, _) = tab()
    let added = try tab.faces.editor.openDiff(id("new.txt", .workingTree))
    waitRows(added, "未追跡は全部が追加") {
      $0.style(ofLine: 0) == DiffStyle.added && $0.style(ofLine: 2) == DiffStyle.added
    }
    XCTAssertTrue(try engine(added.newSurface).rows.isEmpty, "− 空の行は出ない")
    XCTAssertTrue(try engine(added.newSurface).presentation.numbersOwnLines)
    try FileManager.default.removeItem(at: repo.url("a.txt"))
    let removed = try tab.faces.editor.openDiff(id("a.txt", .workingTree))
    waitRows(removed, "消したファイルは全部が削除") { self.removedLines($0) == [0, 1, 2, 3, 4] }
    XCTAssertNil(removed.document, "新しい側の文書は無い")
    XCTAssertFalse(
      try engine(removed.newSurface).presentation.numbersOwnLines, "存在しない行に番号を描かない")
  }

  func testAChangeFromTheFirstLineOpensAtTheTopOfTheDocument() throws {
    let lines = (0..<200).map { "line \($0)" }
    try repo.write("gone.txt", lines.joined(separator: "\n") + "\n")
    try repo.write("head.txt", lines.joined(separator: "\n") + "\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "long"]).isSuccess)
    try FileManager.default.removeItem(at: repo.url("gone.txt"))
    try repo.write("head.txt", lines[100...].joined(separator: "\n") + "\n")
    let (tab, _) = tab()
    for path in ["gone.txt", "head.txt"] {
      let diff = try tab.faces.editor.openDiff(id(path, .workingTree))
      waitRows(diff, "\(path): 削除行が届く") { !self.removedLines($0).isEmpty }
      pumpMain(until: { diff.placement == .placed }, "\(path): 最初の変更区間へ送る")
      let surface = try engine(diff.newSurface)
      surface.flush()
      XCTAssertLessThan(surface.viewportLines.visible, 100, "前提: 削除行は見えている高さより長い")
      XCTAssertEqual(surface.viewportLines.first, 0, "\(path): 削除行の頭から見える")
    }
  }

  func testOneSidedStagedDiffsShowNoLineThatDoesNotExist() throws {
    try repo.write("n.txt", "aaa")
    XCTAssertTrue(repo.git(["add", "n.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["rm", "-q", "a.txt"]).isSuccess)
    let (tab, window) = tab()
    let added = try tab.faces.editor.openDiff(id("n.txt", .staged))
    waitRows(added, "+ aaa") { $0.style(ofLine: 0) == DiffStyle.stagedAdded }
    XCTAssertEqual(removedLines(try engine(added.newSurface).rows), [], "− 空の行は出ない")
    let removed = try tab.faces.editor.openDiff(id("a.txt", .staged))
    waitRows(removed, "全部の行が削除") { self.removedLines($0) == [0, 1, 2, 3, 4] }
    XCTAssertFalse(try engine(removed.newSurface).presentation.numbersOwnLines)

    let reopened = try tab.faces.editor.openDiff(id("n.txt", .staged))
    waitRows(reopened, "+ aaa") { $0.style(ofLine: 0) == DiffStyle.stagedAdded }
    resize(window, width: Self.sideWidth)
    pumpMain(until: { reopened.oldSurface != nil }, "並列")
    let left = try engine(reopened.oldSurface)
    let pads = left.rows.contents.flatMap { content -> [InsertedLine] in
      guard case .lines(let lines) = content else { return [] }
      return lines.filter { $0.line == nil }
    }
    XCTAssertEqual(pads.count, 1, "左は + aaa に並ぶ詰め物だけ")
    XCTAssertEqual(left.rows.style(ofLine: 0), nil, "左の空の行は削除ではない")
    XCTAssertFalse(left.presentation.numbersOwnLines, "左の空の行に番号を描かない")
    XCTAssertTrue(try engine(reopened.newSurface).presentation.numbersOwnLines)
  }

  func testUnavailableDiffsShowAReason() throws {
    try Data([0xFF, 0xFE, 0x00, 0x01]).write(to: repo.url("bin.dat"))
    try repo.write("d.txt", "d\n")
    XCTAssertTrue(repo.git(["add", "bin.dat", "d.txt"]).isSuccess)
    try FileManager.default.removeItem(at: repo.url("d.txt"))
    try repo.write("d.txt/inner.txt", "x\n")
    try FileManager.default.createSymbolicLink(
      atPath: repo.url("link.txt").path, withDestinationPath: "a.txt")
    let (tab, _) = tab()
    let pane = tab.faces.view.editor
    let binary = try tab.faces.editor.openDiff(id("bin.dat", .workingTree))
    pumpMain(until: { binary.content == .unavailable(.notText) }, "バイナリ")
    pumpMain(until: { pane.diffNotice == .editorDiffNotText })
    let link = try tab.faces.editor.openDiff(id("link.txt", .workingTree))
    pumpMain(until: { link.content == .unavailable(.symlink) }, "シンボリックリンク")
    XCTAssertNil(pane.diffList?.stack.keySurface, "面が無ければキーの行き先は無い")
    try tab.faces.editor.openDiff(id("d.txt", .workingTree))
    pumpMain(until: { pane.diffNotice == .editorDiffDirectory }, "ディレクトリ")

    XCTAssertTrue(repo.git(["checkout", "-qb", "other"]).isSuccess)
    try repo.write("a.txt", "other\n")
    XCTAssertTrue(repo.git(["commit", "-qam", "other"]).isSuccess)
    XCTAssertTrue(repo.git(["checkout", "-q", "main"]).isSuccess)
    try repo.write("a.txt", "main\n")
    XCTAssertTrue(repo.git(["commit", "-qam", "main"]).isSuccess)
    XCTAssertFalse(repo.git(["merge", "other"]).isSuccess, "前提: 競合する")
    let conflicted = try tab.faces.editor.openDiff(id("a.txt", .staged))
    pumpMain(until: { conflicted.content == .unavailable(.conflicted) }, "競合中")
  }

  func testAStagedRenameComparesTheOriginalPathsHeadVersion() throws {
    XCTAssertTrue(repo.git(["mv", "a.txt", "b.txt"]).isSuccess)
    try repo.write("b.txt", "one\ntwo\nthree\nfour\nfive\n")
    XCTAssertTrue(repo.git(["add", "b.txt"]).isSuccess)
    let (tab, _) = tab()
    let staged = try tab.faces.editor.openDiff(id("b.txt", .staged))
    waitRows(staged, "追加の 1 行") { $0.style(ofLine: 4) == DiffStyle.stagedAdded }
    XCTAssertEqual(staged.old?.text.lineCount, 5, "古い側は a.txt の HEAD の版")
    XCTAssertEqual(staged.newRevision?.text.lineCount, 6)
    XCTAssertTrue(try engine(staged.newSurface).rows.boundaries.isEmpty, "削除行は無い")
    let working = try tab.faces.editor.openDiff(id("b.txt", .workingTree))
    XCTAssertFalse(working === staged)
    XCTAssertTrue(tab.faces.editor.diff(on: .changes) === working)
  }

  func testSideBySideSharesTheScrollAndSwitchingKeepsTheFirstVisibleLine() throws {
    let lines = (0..<200).map { "line \($0)" }
    try repo.write("long.txt", lines.joined(separator: "\n") + "\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "long"]).isSuccess)
    var changed = lines
    changed[120] = "changed 120"
    changed.insert(contentsOf: ["added a", "added b"], at: 150)
    try repo.write("long.txt", changed.joined(separator: "\n") + "\n")
    let (tab, window) = tab()
    let pane = tab.faces.view.editor
    let diff = try tab.faces.editor.openDiff(id("long.txt", .workingTree))
    waitRows(diff, "インライン") { !$0.isEmpty }
    pumpMain(until: { diff.placement == .placed }, "位置を決める")
    openAllFolds(diff)
    let right = try engine(diff.newSurface)
    right.scroll(toFirstLine: 100)
    right.flush()
    let first = right.viewport.top
    XCTAssertEqual(first.line, 100, "前提: 開いた畳みの中の行を先頭に見る")

    resize(window, width: Self.sideWidth)
    pumpMain(until: { diff.oldSurface != nil && diffSurfaceCount(pane) == 2 }, "並列の 2 面")
    var held: MetalTextSurface? = try engine(diff.oldSurface)
    weak var released = held
    try {
      let left = try XCTUnwrap(held)
      XCTAssertTrue(left.partner === right, "左右の面は相手どうし")
      XCTAssertEqual(
        right.presentation, Self.banded(DiffStyle.changesSideRight, DiffFoldBand.plain))
      XCTAssertEqual(left.presentation.foldBand, Self.labeledBand, "字とアイコンは左の面の帯だけ")
      XCTAssertEqual(left.rows.style(ofLine: 120), DiffStyle.removed)
      XCTAssertEqual(right.rows.style(ofLine: 150), DiffStyle.added)
      right.flush()
      XCTAssertEqual(right.viewport.top, first, "見えている先頭の行は保たれる")
    }()

    resize(window, width: Self.sideWidth - 1)
    pumpMain(until: { diff.oldSurface == nil }, "古い側の面を手放す")
    XCTAssertNil(held?.partner, "手放す面は、閉じて共有を外す")
    XCTAssertNil(right.partner, "共有が外れる")
    held = nil
    pumpMain(until: { released == nil }, "古い側の面は手放される")
    XCTAssertEqual(right.presentation, Self.banded(DiffStyle.changesInline, Self.labeledBand))
    right.flush()
    XCTAssertEqual(right.viewport.top, first)
  }

  private func diffSurfaceCount(_ pane: EditorPaneView) -> Int {
    pane.diff.map { $0.shownSurfaces.count } ?? 0
  }

  func testTheFilesDocumentAndItsDiffShareTheReadingPosition() throws {
    let lines = (0..<80).map { "line \($0)" }
    try repo.write("a.txt", lines.joined(separator: "\n") + "\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    var changed = lines
    changed[70] = "CHANGED 70"
    try repo.write("a.txt", changed.joined(separator: "\n") + "\n")
    let (tab, _) = tab()
    let pane = tab.faces.view.editor
    let document = try tab.faces.editor.open(repo.url("a.txt"), as: .pinned)
    let surface = try engine(document.surface)
    let diff = try tab.faces.editor.openDiff(id("a.txt", .workingTree))
    tab.faces.editor.selectScreen(.changes)
    pane.layoutSubtreeIfNeeded()
    waitRows(diff, "変更が出る") { !$0.isEmpty }
    openAllFolds(diff)
    surface.scroll(toFirstLine: 30)
    surface.flush()
    XCTAssertEqual(surface.viewport.top.line, 30, "前提: diff で行 30 を読む")

    tab.faces.editor.show(document)
    pane.layoutSubtreeIfNeeded()
    surface.flush()
    XCTAssertEqual(surface.viewport.top.line, 30, "diff で読んでいた行が Files でも先頭に出る")

    surface.scroll(toFirstLine: 50)
    surface.flush()
    tab.faces.editor.selectScreen(.changes)
    pane.layoutSubtreeIfNeeded()
    surface.flush()
    XCTAssertEqual(surface.viewport.top.line, 50, "Files で読んでいた行が diff でも先頭に出る")
  }

  func testDiffsAreNotPersistedAndTheLocationIsTheRoot() throws {
    try repo.write("b.txt", "b\n")
    let (tab, _) = tab()
    try tab.faces.editor.open(repo.url("b.txt"), as: .pinned)
    try tab.faces.editor.openDiff(id("a.txt", .workingTree))
    try tab.faces.editor.open(repo.url("a.txt"), as: .pinned)
    tab.faces.editor.selectScreen(.changes)
    let documents = try XCTUnwrap(tab.tab.group.groupState()?.editor.documents)
    XCTAssertEqual(documents.open, [repo.url("a.txt").path, repo.url("b.txt").path])
    XCTAssertEqual(documents.active, repo.url("a.txt").path)
    XCTAssertEqual(tab.tab.group.groupState()?.editor.screen, .changes)
    XCTAssertEqual(tab.faces.editorLocation, .root(repo.root))
  }
}
