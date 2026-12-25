import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorDiffStageTests {

  func testMenuItemsDependOnThePressedLineAndTheDiff() throws {
    try write("a.txt") { $0[3] = "EDIT 3" }
    let (tab, _) = makeTab()
    let pane = tab.group.view.editor
    let list = try openAllChangesPane(pane, path: "a.txt").list
    let editing = [.menuCut, .menuCopy, .menuPaste, .editorMenuCopyPathWithLine].map(title)
    let reading = [.menuCopy, .editorMenuCopyPathWithLine].map(title)
    let opening = [.editorMenuOpenFile, .editorMenuEnterReferenceInTerminal].map(title)
    let (stage, unstage, discard) = (
      title(.editorScmStage), title(.editorScmUnstage), title(.editorScmDiscard)
    )

    XCTAssertEqual(
      groups(try menu(list, "a.txt", .document(3))), [editing, [stage] + opening, [discard]],
      "足した行")
    XCTAssertEqual(
      groups(try menu(list, "a.txt", .inserted(source: 0, line: 3))),
      [reading, [stage] + opening, [discard]], "消した行")
    XCTAssertEqual(
      groups(try menu(list, "a.txt", .document(5))), [editing, opening], "変更の無い行")

    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    let staged = try open(key("a.txt", .staged), in: tab)
    XCTAssertEqual(
      groups(try menu(staged, "a.txt", .document(3))), [reading, [unstage] + opening],
      "ステージ済みの差分")

    let parent = repo.head()
    XCTAssertTrue(repo.git(["commit", "-qm", "edit"]).isSuccess)
    let oid = repo.head()
    pumpMain(until: { pane.scm.graph?.commits.first?.oid == oid }, "グラフにコミットが出る")
    let commit = EditorDiff.CommitDiff(
      oid: oid, parent: parent, originalPath: nil, origin: .changes)
    let committed = try open(key("a.txt", .commit(commit)), in: tab)
    XCTAssertEqual(
      groups(try menu(committed, "a.txt", .document(3))), [reading, opening], "コミットの差分")
  }

  func testTheHeaderMenuActsOnItsFileWithoutMovingTheFocus() throws {
    try commitSecondFile()
    try write("a.txt") { $0[3] = "EDIT 3" }
    try write("b.txt") { $0[3] = "STAGED 3" }
    XCTAssertTrue(repo.git(["add", "b.txt"]).isSuccess)
    try write("b.txt") {
      $0[3] = "STAGED 3"
      $0[8] = "EDIT 8"
    }
    let (tab, window) = makeTab(height: 900)
    let pane = tab.group.view.editor
    let list = try openTwoFiles(pane)
    _ = try menu(list, "a.txt", .document(3))
    let focused = pane.scmList.list
    XCTAssertTrue(window.makeFirstResponder(focused))
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
    let surface = try XCTUnwrap(stack.place.keySurface)

    let menu = try headerMenu(list, "b.txt")
    XCTAssertEqual(
      groups(menu),
      [
        [
          .editorScmStage, .editorScmUnstage, .editorMenuOpenFile,
          .editorMenuEnterReferenceInTerminal, .editorMenuRevealInFinder,
        ].map(title), [.editorMenuCopyPath, .editorMenuCopyRelativePath].map(title),
        [title(.editorScmDiscard)],
      ], "一部ステージ済み")
    XCTAssertTrue(window.firstResponder === focused, "焦点は左の列のまま")
    XCTAssertTrue(stack.place.keySurface === surface, "差分の中のキー入力の行き先は a.txt のまま")

    try choose(.editorScmDiscard, in: menu)
    XCTAssertEqual(work("b.txt", 8), "EDIT 8", "確かめるまで破棄しない")
    pane.confirm.confirm()
    pumpMain(until: { self.work("b.txt", 8) == "line 8" }, "b.txt が index の版へ戻る")
    XCTAssertEqual(work("b.txt", 3), "STAGED 3", "ステージ済みの変更は残る")
    XCTAssertEqual(work("a.txt", 3), "EDIT 3", "キー入力の行き先の a.txt は変わらない")
  }

  func testTheMenuActsOnThePressedFileWhileAnotherHasTheFocus() throws {
    try commitSecondFile()
    try write("a.txt") { $0[3] = "EDIT 3" }
    try write("b.txt") {
      $0[3] = "EDIT 3"
      $0[8] = "EDIT 8"
    }
    let (tab, _) = makeTab(height: 900)
    let pane = tab.group.view.editor
    let list = try openTwoFiles(pane)
    _ = try menu(list, "a.txt", .document(3))

    let menu = try menu(list, "b.txt", .document(3))
    XCTAssertEqual(try reference(menu), "b.txt:4")
    try choose(.editorScmDiscard, in: menu)
    XCTAssertEqual(work("b.txt", 3), "EDIT 3", "確かめるまで破棄しない")
    pane.confirm.confirm()
    pumpMain(until: { self.work("b.txt", 3) == "line 3" }, "押した行が戻る")
    XCTAssertEqual(work("b.txt", 8), "EDIT 8", "別のかたまりは残る")
    XCTAssertEqual(work("a.txt", 3), "EDIT 3", "焦点のある a.txt は変わらない")
  }

  func testBothSidesOfASplitDiffActOnThePressedLine() throws {
    try write("a.txt") {
      $0.insert("NEW", at: 9)
      $0.remove(at: 3)
    }
    let (tab, _) = makeTab(width: 1280)
    let pane = tab.group.view.editor
    let list = try openAllChangesPane(pane, path: "a.txt", waitForSide: true).list

    let right = try menu(list, "a.txt", .document(8))
    XCTAssertEqual(try copied(right), "NEW")
    XCTAssertEqual(try reference(right), "a.txt:9")

    let left = try menu(list, "a.txt", .document(3), onOldSide: true)
    XCTAssertEqual(try copied(left), "line 3")
    XCTAssertEqual(try reference(left), "a.txt:4", "次に並ぶ line 4 の行の番号")
    try choose(.editorScmStage, in: left)
    pumpMain(until: { !self.index("a.txt").contains("line 3") }, "消した行だけがステージされる")
    XCTAssertFalse(index("a.txt").contains("NEW"), "右の足した行はステージされない")
  }

  func testARemovedLineIsNumberedByTheNextLineEvenWhereLinesWereAdded() throws {
    try write("a.txt") { $0.remove(at: 3) }
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    try write("a.txt") { $0[3] = "NEW" }
    let (tab, _) = makeTab(width: 1280)
    let list = try openAllChangesPane(tab.group.view.editor, path: "a.txt", waitForSide: true).list
    let removed = try menu(list, "a.txt", .document(3), onOldSide: true)
    XCTAssertEqual(try copied(removed), "line 3")
    XCTAssertEqual(try reference(removed), "a.txt:4")
  }

  func testTheLinesSelectedByNumberTakePrecedence() throws {
    try write("a.txt") {
      for line in 2...6 { $0[line] = "EDIT \(line)" }
      $0[9] = "EDIT 9"
    }
    let (tab, _) = makeTab(width: 1280)
    let pane = tab.group.view.editor
    let opened = try openAllChangesPane(pane, path: "a.txt", waitForSide: true)
    let list = opened.list
    let right = try XCTUnwrap(opened.diff.newSurface as? MetalTextSurface)
    let text = try XCTUnwrap(right.currentContent?.text)
    right.selectedRange = NSRange(
      location: text.lineStart(3), length: text.lineStart(8) - text.lineStart(3))
    for line in 2...4 {
      opened.diff.surface(
        right,
        didSelectNumbers: .toggle(.document(line), group: DiffStageBucket.unstaged.rawValue))
    }
    XCTAssertGreaterThan(right.selectedRange.length, 0, "前提: 本文の選択が残っている")

    let selected = try menu(list, "a.txt", .document(3))
    XCTAssertEqual(
      groups(selected),
      [
        [.menuCut, .menuCopy, .menuPaste, .editorMenuCopyPathWithLine].map(title),
        [L10n.format(.editorDiffStageSelectedOther, .ja, 3)]
          + [.editorMenuOpenFile, .editorMenuEnterReferenceInTerminal].map(title),
        [L10n.format(.editorDiffDiscardSelectedOther, .ja, 3)],
      ])
    XCTAssertEqual(selected.item(withTitle: title(.menuCut))?.isEnabled, false, "選んだ行は切り取れない")
    XCTAssertEqual(right.selectedRange.length, 0, "ペーストが置き換えないよう、本文の選択は外れる")
    XCTAssertEqual(try copied(selected), "EDIT 2\nEDIT 3\nEDIT 4")
    XCTAssertEqual(try reference(selected), "a.txt:3-5")

    right.selectedRange = NSRange(
      location: text.lineStart(8), length: text.lineStart(10) - text.lineStart(8))
    let outside = try menu(list, "a.txt", .document(9))
    XCTAssertNotNil(outside.item(withTitle: title(.editorScmStage)), "選んだ行の外はかたまり")
    XCTAssertEqual(try reference(outside), "a.txt:9-10", "本文の選択の行")
    XCTAssertEqual(list.lineSelection?.count, 3, "番号の選択は残る")
    XCTAssertFalse(pane.selectionBannerHost.isHidden)

    selected.performActionForItem(
      at: selected.indexOfItem(withTitle: L10n.format(.editorDiffStageSelectedOther, .ja, 3)))
    pumpMain(until: { self.index("a.txt").contains("EDIT 4") }, "選んだ行がステージされる")
    XCTAssertEqual(
      index("a.txt").filter { $0.hasPrefix("EDIT") }, ["EDIT 2", "EDIT 3", "EDIT 4"],
      "ステージされるのは選んだ行だけ")
  }

  func testPartialItemsAreRefusedOnceTheLinesHaveChanged() throws {
    try write("a.txt") { $0[3] = "SEEN" }
    let (tab, _) = makeTab()
    let pane = tab.group.view.editor
    let opened = try openAllChangesPane(pane, path: "a.txt")
    let before = try menu(opened.list, "a.txt", .document(3))
    let document = try XCTUnwrap(opened.diff.document)

    try write("a.txt") { $0[3] = "UNSEEN" }
    pumpMain(
      until: { self.bodyText(document).contains("UNSEEN") && opened.diff.isCaughtUp },
      "差分が新しい中身に追いつく")
    let scm = pane.scm
    try choose(.editorScmStage, in: before)
    pumpMain(until: { scm.control.failure != nil && scm.control.operations.isEmpty }, "ステージの失敗")
    XCTAssertEqual(scm.control.failure?.kind, .stage)
    XCTAssertEqual(index("a.txt").dropFirst(3).first, "line 3", "見ていない行をステージしない")

    try choose(.editorScmDiscard, in: before)
    pane.confirm.confirm()
    pumpMain(
      until: {
        scm.control.failure?.kind == .discard && scm.control.operations.isEmpty
      }, "破棄の失敗")
    XCTAssertEqual(work("a.txt", 3), "UNSEEN", "見ていない行を破棄しない")

    try choose(.editorScmStage, in: try menu(opened.list, "a.txt", .document(3)))
    pumpMain(until: { self.index("a.txt").dropFirst(3).first == "UNSEEN" }, "右クリックし直すとステージできる")
  }

  func testDiscardingAnUntrackedFileIsRefusedOnceItHasChanged() throws {
    try repo.write("new.txt", "SEEN\n")
    let (tab, _) = makeTab()
    let pane = tab.group.view.editor
    let scm = pane.scm
    let opened = try openAllChangesPane(pane, path: "new.txt")
    let document = try XCTUnwrap(opened.diff.document)
    try choose(.editorScmDiscard, in: try menu(opened.list, "new.txt", .document(0)))
    XCTAssertTrue(pane.confirm.isShown, "確かめる")
    try repo.write("new.txt", "UNSEEN\n")
    pane.confirm.confirm()
    pumpMain(until: { scm.control.failure != nil && scm.control.operations.isEmpty }, "破棄の失敗")
    XCTAssertEqual(work("new.txt", 0), "UNSEEN", "見ていない中身を破棄しない")

    pumpMain(
      until: { self.bodyText(document).contains("UNSEEN") && opened.diff.isCaughtUp },
      "差分が新しい中身に追いつく")
    try choose(.editorScmDiscard, in: try menu(opened.list, "new.txt", .document(0)))
    pane.confirm.confirm()
    pumpMain(
      until: { !FileManager.default.fileExists(atPath: self.repo.url("new.txt").path) },
      "右クリックし直すとゴミ箱へ移る")
  }

  private func write(_ path: String, _ change: (inout [String]) -> Void) throws {
    var lines = (0..<12).map { "line \($0)" }
    change(&lines)
    try repo.write(path, lines.joined(separator: "\n") + "\n")
  }

  private func commitSecondFile() throws {
    try write("b.txt") { _ in }
    XCTAssertTrue(repo.git(["add", "b.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "b"]).isSuccess)
  }

  func work(_ path: String, _ line: Int) -> String? {
    let text = try? String(contentsOf: repo.url(path), encoding: .utf8)
    return text?.components(separatedBy: "\n").dropFirst(line).first
  }

  func index(_ path: String) -> [String] {
    repo.git(["show", ":" + path]).stdoutText.components(separatedBy: "\n")
  }

  private func openTwoFiles(_ pane: EditorPaneView) throws -> EditorDiffList {
    let list = try openAllChangesPane(pane, path: "a.txt").list
    pumpMain(
      until: { list.diff(of: self.key("b.txt", .allChanges))?.isCaughtUp == true }, "b.txt の差分")
    return list
  }

  func open(_ key: EditorDiff.Key, in tab: WorkspaceTab) throws -> EditorDiffList {
    let diff = try tab.group.editor.openDiff(key)
    pumpMain(until: { diff.isCaughtUp && diff.applied != nil }, "\(key.kind) の差分")
    return try XCTUnwrap(tab.group.view.editor.diffList)
  }

  func menu(
    _ list: EditorDiffList, _ path: String, _ row: NumberSelectRow, onOldSide: Bool = false,
    bucket: DiffStageBucket = .unstaged, segment: Int = 0,
    x: ((MetalTextSurface) -> CGFloat)? = nil,
    file: StaticString = #filePath, line: UInt = #line
  ) throws -> NSMenu {
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack, file: file, line: line)
    stack.place.view.pasteboard = AppPasteboard.current
    list.prepareToShow()
    stack.place.flush()
    let key = try XCTUnwrap(list.files.first { $0.path == path }, file: file, line: line)
    let diff = try XCTUnwrap(list.diff(of: key), file: file, line: line)
    let surface = try XCTUnwrap(
      (onOldSide ? diff.oldSurface : diff.newSurface) as? MetalTextSurface, file: file, line: line)
    let top: Double =
      switch row {
      case .document(let line): surface.rows.y(ofLine: line)
      case .inserted:
        try XCTUnwrap(
          surface.contentTop(of: row, group: bucket.rawValue), file: file, line: line)
      }
    let point = surface.viewRect(
      CGRect(
        x: x?(surface) ?? surface.surfaceLayout.text.minX + 2,
        y: surface.topInset + CGFloat(top - surface.scrollPosition.y)
          + (CGFloat(segment) + 0.5) * surface.config.lineHeight, width: 0, height: 0)
    ).origin
    return try XCTUnwrap(
      rightClick(stack.place.view, at: point), "メニューが出る", file: file, line: line)
  }

  private func headerMenu(_ list: EditorDiffList, _ path: String) throws -> NSMenu {
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
    stack.place.flush()
    let key = try XCTUnwrap(list.files.first { $0.path == path })
    let frame = try XCTUnwrap(
      stack.buttonFrame(
        of: AnyHashable(DiffHeaderControl.openFile), in: try XCTUnwrap(list.header(of: key))))
    return try XCTUnwrap(
      rightClick(stack.place.view, at: NSPoint(x: frame.midX, y: frame.midY)), "メニューが出る")
  }

  func copied(_ menu: NSMenu) throws -> String? {
    try choose(.menuCopy, in: menu)
    return AppPasteboard.current.string(forType: .string)
  }

  func reference(_ menu: NSMenu) throws -> String? {
    try choose(.editorMenuCopyPathWithLine, in: menu)
    return AppPasteboard.current.string(forType: .string)
  }
}
