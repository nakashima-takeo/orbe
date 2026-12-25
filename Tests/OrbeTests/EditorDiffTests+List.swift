import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorDiffTests {
  func changedFiles(_ count: Int) throws -> [String] {
    let paths = (0..<count).map { String(format: "f%02d.txt", $0) }
    let lines = (0..<60).map { "line \($0)" }
    for path in paths { try repo.write(path, lines.joined(separator: "\n") + "\n") }
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "files"]).isSuccess)
    var changed = lines
    changed[30] = "CHANGED 30"
    for path in paths { try repo.write(path, changed.joined(separator: "\n") + "\n") }
    return paths
  }

  func openList(_ tab: WorkspaceTab, _ paths: [String]) throws -> EditorDiffList {
    tab.group.editor.selectScreen(.changes)
    let list = try tab.group.editor.showDiffList(
      .section(.changes), files: paths.map { id($0, .workingTree) }, lead: nil)
    tab.group.view.editor.layoutSubtreeIfNeeded()
    pumpMain(
      until: {
        let visible = list.stack.visibleSections.compactMap { $0.base as? EditorDiff.Key }
        return !visible.isEmpty && visible.allSatisfy { list.diff(of: $0)?.content == .ready }
      }, "見えている区画の差分が揃う")
    return list
  }

  private func stack(_ list: EditorDiffList) throws -> MetalSurfaceStack {
    try XCTUnwrap(list.stack as? MetalSurfaceStack)
  }

  func testAListPreparesOnlyTheNearbySectionsAndReleasesTheFarOnes() throws {
    let paths = try changedFiles(30)
    let (tab, _) = tab()
    let list = try openList(tab, paths)
    pumpMain(until: { !list.preparingScheduled }, "近くの区画を用意し終える")
    let near = Set(list.stack.nearbySections.compactMap { $0.base as? EditorDiff.Key })
    XCTAssertEqual(Set(list.prepared.keys), near, "用意しているのは近くの区画")
    XCTAssertLessThan(list.prepared.count, paths.count / 2, "前提: 全部は用意しない")
    let first = id(paths[0], .workingTree)
    XCTAssertTrue(list.stack.visibleSections.first == AnyHashable(first), "一覧は先頭から出す")

    let last = id(paths[paths.count - 1], .workingTree)
    list.stack.scroll(toSection: AnyHashable(last))
    try stack(list).place.flush()
    pumpMain(
      until: { !list.preparingScheduled && list.diff(of: last)?.content == .ready },
      "行き先の近くを用意する")
    XCTAssertTrue(list.stack.keySurface === list.diff(of: first)?.newSurface, "前提: キーの行き先は先頭の区画")
    XCTAssertNil(list.diff(of: id(paths[1], .workingTree)), "遠くへ外れた区画は手放す")
    let nearLast = Set(list.stack.nearbySections.compactMap { $0.base as? EditorDiff.Key })
    XCTAssertEqual(
      Set(list.prepared.keys), nearLast.union([first]),
      "用意しているのは行き先の近くの区画と、範囲の外でもキーの行き先の区画")
  }

  func testTheKeyGoesToTheFirstVisibleFileEvenIfALaterDiffIsReadyFirst() throws {
    try repo.write("f00.txt", "a\nb\nc\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "f00"]).isSuccess)
    try repo.write("f00.txt", "a\nB\nc\n")
    try repo.write("f01.txt", "new\n")
    let first = id("f00.txt", .workingTree)
    let later = id("f01.txt", .workingTree)
    let (tab, _) = tab()
    let list = try openList(tab, ["f00.txt", "f01.txt"])
    XCTAssertTrue(list.stack.visibleSections.contains(AnyHashable(later)), "前提: 後ろのファイルも見えている")
    XCTAssertTrue(list.stack.keySurface === list.diff(of: first)?.newSurface, "キーの行き先は先頭のファイル")
  }

  func testAListPreparesTheVisibleFilesInTheTurnItIsShown() throws {
    let paths = try changedFiles(3)
    let (tab, _) = tab()
    tab.group.editor.selectScreen(.changes)
    let list = try tab.group.editor.showDiffList(
      .section(.changes), files: paths.map { id($0, .workingTree) }, lead: nil)
    tab.group.view.editor.layoutSubtreeIfNeeded()
    let visible = list.stack.visibleSections.compactMap { $0.base as? EditorDiff.Key }
    XCTAssertFalse(visible.isEmpty, "前提: 配置で見えている区画が決まる")
    XCTAssertTrue(visible.allSatisfy { list.diff(of: $0) != nil }, "見えている区画の差分がある")
  }

  func testTheHeaderToggleCollapsesOnlyThatFileAndReopensIt() throws {
    let paths = try changedFiles(3)
    let (tab, _) = tab()
    let list = try openList(tab, paths)
    let (a, b) = (id(paths[0], .workingTree), id(paths[1], .workingTree))
    pumpMain(until: { list.diff(of: b)?.content == .ready }, "2 番目の区画を用意する")
    let diffB = try XCTUnwrap(list.diff(of: b))
    diffB.surface(try XCTUnwrap(diffB.shownSurfaces.first), didPressFold: 0)
    let opened = diffB.folding.opened
    XCTAssertFalse(opened.isEmpty, "前提: 帯を押して未変更行を開いた")

    try XCTUnwrap(list.header(of: b)).zone(.pressed(DiffHeaderControl.toggle))
    XCTAssertTrue(list.isCollapsed(b))
    if case .none = list.body(of: b) {} else { XCTFail("畳んだ区画は見出しだけ") }
    XCTAssertFalse(list.isCollapsed(a), "ほかのファイルは畳まれない")
    if case .surface = list.body(of: a) {} else { XCTFail("ほかのファイルは中身を出したまま") }
    XCTAssertEqual(list.header(of: b)?.value?.collapsed, true, "見出しのトグルは畳んだ状態を示す")

    try XCTUnwrap(list.header(of: b)).zone(.pressed(DiffHeaderControl.toggle))
    XCTAssertFalse(list.isCollapsed(b))
    pumpMain(until: { list.diff(of: b)?.content == .ready }, "開き直すと差分を用意する")
    if case .surface = list.body(of: b) {} else { XCTFail("開き直すと中身が出る") }
    XCTAssertEqual(list.diff(of: b)?.folding.opened, opened, "開いた未変更行は残る")
  }

  func testRevealingALineOfACollapsedFileOpensItAndShowsTheLine() throws {
    let paths = try changedFiles(12)
    let (tab, _) = tab()
    let list = try openList(tab, paths)
    let target = id(paths[9], .workingTree)
    list.setCollapsed(true, of: target)

    list.reveal(.line(DiffLine(version: .new, line: 30)), in: target)
    XCTAssertFalse(list.isCollapsed(target), "畳みを解く")
    pumpMain(
      until: {
        guard let diff = list.diff(of: target), let surface = diff.newSurface as? MetalTextSurface
        else { return false }
        surface.flush()
        return diff.lineReveal == nil && surface.viewport.lines.contains { $0.contains(30) }
      }, "その行が見える")
  }

  func testTypingInAListSectionAndSavingWritesThatFile() throws {
    let paths = try changedFiles(3)
    let (tab, _) = tab()
    let pane = tab.group.view.editor
    let list = try openList(tab, paths)
    let key = id(paths[1], .workingTree)
    pumpMain(until: { list.diff(of: key)?.content == .ready }, "2 番目の区画を用意する")
    let diff = try XCTUnwrap(list.diff(of: key))
    let surface = try engine(diff.newSurface)
    pane.focusDiff(surface)
    XCTAssertTrue(list.keyDiff === diff, "キーの行き先の区画")
    surface.selectedRange = NSRange(location: 0, length: 0)
    surface.placeView.perform(#selector(NSResponder.insertText(_:)), with: "Z")
    XCTAssertTrue(try XCTUnwrap(diff.document).isDirty)

    XCTAssertTrue(pane.performKeyEquivalent(with: .key("s")))
    XCTAssertFalse(try XCTUnwrap(diff.document).isDirty)
    XCTAssertTrue(
      try String(contentsOf: repo.url(paths[1]), encoding: .utf8).hasPrefix("Zline 0\n"),
      "打った区画のファイルを保存する")
    XCTAssertTrue(
      try String(contentsOf: repo.url(paths[0]), encoding: .utf8).hasPrefix("line 0\n"),
      "ほかのファイルは変わらない")
  }

  func testAnUnsavedDocumentSurvivesItsSectionBeingReleased() throws {
    let paths = try changedFiles(30)
    let (tab, _) = tab()
    let pane = tab.group.view.editor
    let list = try openList(tab, paths)
    let (first, second) = (id(paths[0], .workingTree), id(paths[1], .workingTree))
    pumpMain(until: { list.diff(of: second)?.content == .ready }, "2 番目の区画を用意する")
    let diff = try XCTUnwrap(list.diff(of: first))
    let document = try XCTUnwrap(diff.document)
    let surface = try engine(diff.newSurface)
    pane.focusDiff(surface)
    surface.selectedRange = NSRange(location: 0, length: 0)
    surface.placeView.perform(#selector(NSResponder.insertText(_:)), with: "Z")
    pane.focusDiff(try XCTUnwrap(list.diff(of: second)?.newSurface))

    list.stack.scroll(toSection: AnyHashable(id(paths[paths.count - 1], .workingTree)))
    try stack(list).place.flush()
    pumpMain(until: { list.diff(of: first) == nil }, "先頭の区画を手放す")
    XCTAssertTrue(tab.group.editor.documents.contains { $0 === document }, "未保存の文書は列に残る")

    list.stack.scroll(toSection: AnyHashable(first))
    try stack(list).place.flush()
    pumpMain(until: { list.diff(of: first)?.content == .ready }, "先頭の区画を用意し直す")
    XCTAssertTrue(list.diff(of: first)?.document === document, "同じ文書が載る")
    XCTAssertTrue(bodyText(document).hasPrefix("Zline 0\n"), "打った字のまま")
  }

  func testTheModeAndTheDividerAreSharedByEveryFile() throws {
    let paths = try changedFiles(3)
    let (tab, _) = tab(width: Self.sideWidth)
    let pane = tab.group.view.editor
    let list = try openList(tab, paths)
    let keys = paths.map { id($0, .workingTree) }
    pumpMain(
      until: { keys.allSatisfy { list.diff(of: $0)?.shownSurfaces.count == 2 } }, "全部のファイルが並列")
    pane.moveDiffDivider(toLeft: 600)
    for key in keys {
      let diff = try XCTUnwrap(list.diff(of: key))
      XCTAssertEqual(try engine(diff.oldSurface).size.width, 600, "\(key.path): 左の幅は共通")
    }
  }

  func testAListStartsAtTheTopAndKeepsTheFilesPosition() throws {
    let paths = try changedFiles(2)
    let (tab, _) = tab()
    let document = try tab.group.editor.open(repo.url(paths[0]), as: .pinned)
    let surface = try engine(document.surface)
    tab.group.editor.selectScreen(.files)
    tab.group.view.editor.layoutSubtreeIfNeeded()
    surface.scroll(toFirstLine: 45)
    surface.flush()
    let filesTop = surface.viewport.top
    XCTAssertEqual(filesTop.line, 45, "前提: Files で行 45 を読む")

    let list = try openList(tab, paths)
    let key = id(paths[0], .workingTree)
    XCTAssertTrue(list.diff(of: key)?.document === document, "前提: 区画の新しい側は開いている文書")
    XCTAssertTrue(list.stack.visibleSections.first == AnyHashable(key), "先頭の区画から出す")
    XCTAssertEqual(try stack(list).place.scroll.peek(at: CACurrentMediaTime()).position.y, 0)

    tab.group.editor.show(document)
    tab.group.view.editor.layoutSubtreeIfNeeded()
    surface.flush()
    XCTAssertEqual(surface.viewport.top, filesTop, "Files の位置は一覧で動かない")
  }

  func testTheSessionKeepsTheListWhileItsFilesAreShownAlone() throws {
    let paths = try changedFiles(2)
    let (tab, _) = tab()
    detachBodyFromChanges(tab)
    let editor = tab.group.editor
    let list = try openList(tab, paths)
    let keys = paths.map { id($0, .workingTree) }
    try XCTUnwrap(list.header(of: keys[1])).zone(.pressed(DiffHeaderControl.toggle))

    try editor.openDiff(keys[0], returnTo: .dynamic(keeping: .section(.changes)))
    XCTAssertEqual(editor.diff(on: .changes)?.id, keys[0], "本体は個別")
    XCTAssertTrue(editor.heldDiffList(on: .changes)?.list === list, "一覧は保つ")
    XCTAssertNil(editor.pinnedReturnList(on: .changes), "一覧以外からは戻り先を固定しない")

    let shown = try editor.showDiffList(.section(.changes), files: keys, lead: nil)
    XCTAssertTrue(shown === list, "同じ並びを出し直す")
    XCTAssertNil(editor.diff(on: .changes), "個別は手放す")
    XCTAssertTrue(list.isCollapsed(keys[1]), "区画ごとの状態が残る")

    try editor.openDiff(keys[0], returnTo: .dynamic(keeping: .section(.staged)))
    XCTAssertNil(editor.heldDiffList(on: .changes), "識別が違えば手放す")
  }

  func testOpeningAFileFromAListShowsWhereTheSectionWas() throws {
    let lines = (0..<80).map { "line \($0)" }
    try repo.write("a.txt", lines.joined(separator: "\n") + "\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    var changed = lines
    changed[75] = "CHANGED 75"
    try repo.write("a.txt", changed.joined(separator: "\n") + "\n")
    let (tab, _) = tab()
    let document = try tab.group.editor.open(repo.url("a.txt"), as: .pinned)
    let list = try openList(tab, ["a.txt"])
    let key = id("a.txt", .workingTree)
    let diff = try XCTUnwrap(list.diff(of: key))
    XCTAssertTrue(diff.document === document, "前提: 区画の新しい側は開いている文書")
    let surface = try engine(document.surface)
    openAllFolds(diff)
    list.reveal(.line(DiffLine(version: .new, line: 50)), in: key)
    pumpMain(
      until: {
        surface.flush()
        return diff.lineReveal == nil && surface.viewport.lines.contains { $0.contains(50) }
      }, "前提: 区画の途中が見える")
    let shown = surface.viewport.top
    XCTAssertGreaterThan(shown.line, 0, "前提: 区画の途中が見えている")

    try XCTUnwrap(list.header(of: key)).zone(.pressed(DiffHeaderControl.openFile))
    tab.group.view.editor.layoutSubtreeIfNeeded()
    surface.flush()
    XCTAssertTrue(tab.group.editor.activeDocument === document)
    XCTAssertEqual(surface.viewport.top, shown, "一覧で見えていた所から出る")
  }

  private struct ReadingInFiles {
    let tab: WorkspaceTab
    let document: EditorDocument
    let list: EditorDiffList
    let key: EditorDiff.Key
  }

  private func readLine45ThenOpenList(_ paths: [String]) throws -> ReadingInFiles {
    let (tab, _) = tab()
    let document = try tab.group.editor.open(repo.url(paths[0]), as: .pinned)
    let surface = try engine(document.surface)
    tab.group.editor.selectScreen(.files)
    tab.group.view.editor.layoutSubtreeIfNeeded()
    surface.scroll(toFirstLine: 45)
    surface.flush()
    XCTAssertEqual(surface.viewport.top.line, 45, "前提: Files で行 45 を読む")
    let list = try openList(tab, paths)
    let key = id(paths[0], .workingTree)
    XCTAssertTrue(list.diff(of: key)?.document === document, "前提: 区画の新しい側は開いている文書")
    return ReadingInFiles(tab: tab, document: document, list: list, key: key)
  }

  private func filesTopLine(_ tab: WorkspaceTab, _ document: EditorDocument) throws -> Int {
    tab.group.editor.show(document)
    tab.group.view.editor.layoutSubtreeIfNeeded()
    let surface = try engine(document.surface)
    surface.flush()
    return surface.viewport.top.line
  }

  func testAFilePassedInTheListComesBackToTheLineReadInFiles() throws {
    let paths = try changedFiles(2)
    let reading = try readLine45ThenOpenList(paths)
    let (tab, document, list, key) = (reading.tab, reading.document, reading.list, reading.key)
    list.setCollapsed(true, of: key)
    XCTAssertNil(list.lenders[ObjectIdentifier(document)], "前提: 畳んだ区画は文書の面を返した")
    XCTAssertEqual(try filesTopLine(tab, document), 45, "Files で読んでいた行")
  }

  func testReopeningAPassedFileInTheListStillComesBackToTheLineReadInFiles() throws {
    let paths = try changedFiles(2)
    let reading = try readLine45ThenOpenList(paths)
    let (tab, document, list, key) = (reading.tab, reading.document, reading.list, reading.key)
    list.setCollapsed(true, of: key)
    XCTAssertNil(list.lenders[ObjectIdentifier(document)], "前提: 畳んだ区画は文書の面を返した")
    list.setCollapsed(false, of: key)
    pumpMain(
      until: { list.lenders[ObjectIdentifier(document)] != nil }, "開き直すと文書の面を借りる")
    XCTAssertEqual(try filesTopLine(tab, document), 45, "Files で読んでいた行")
  }
}
