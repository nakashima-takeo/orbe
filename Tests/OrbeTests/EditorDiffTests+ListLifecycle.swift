import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorDiffTests {
  func testCollapsingASectionDetachesSynchronouslyWithoutLeakingOrCorruptingReopenedSingle() throws
  {
    try repo.write("a.txt", "one\nTWO\nthree\nfour\n")
    try repo.write("b.txt", "alpha\nbeta\n")
    let (tab, _) = tab()
    detachBodyFromChanges(tab)
    let editor = tab.group.editor
    let sharedB = try editor.open(repo.url("b.txt"), as: .pinned)
    editor.selectScreen(.changes)
    let keyA = id("a.txt", .workingTree)
    let keyB = id("b.txt", .workingTree)
    let list = try editor.showDiffList(.section(.changes), files: [keyA, keyB], lead: nil)
    tab.group.view.editor.layoutSubtreeIfNeeded()
    pumpMain(
      until: { list.diff(of: keyA)?.content == .ready && list.diff(of: keyB)?.content == .ready },
      "前提: 2 区画が用意される")
    var docA: EditorDocument? = try XCTUnwrap(list.diff(of: keyA)?.document)
    weak var weakDocA: EditorDocument?
    weakDocA = docA
    XCTAssertEqual(docA?.comparisonPurpose, .diff, "前提: diff のための比べになっている")
    XCTAssertTrue(editor.holds(try XCTUnwrap(docA)), "前提: セッションが文書を保持している")
    XCTAssertTrue(list.diff(of: keyB)?.document === sharedB, "前提: b.txt は同一文書を共有")

    list.setCollapsed(true, of: keyA)
    XCTAssertTrue(list.pendingDetach.isEmpty, "perform のトランザクション内で同期に drain 済み")
    XCTAssertEqual(docA?.comparisonPurpose, .marks, "同期に行の印のための比べへ戻る")
    XCTAssertFalse(editor.holds(try XCTUnwrap(docA)), "開いている列に無い文書はセッションから外れる")
    docA = nil
    pumpMain(until: { weakDocA == nil }, "EditorSession.held にも残らず文書が実解放される")

    list.setCollapsed(true, of: keyB)
    XCTAssertEqual(sharedB.comparisonPurpose, .marks, "同期に一度行の印のための比べへ戻る")
    let single = try editor.openDiff(keyB, returnTo: .dynamic(keeping: .section(.changes)))
    XCTAssertTrue(single.document === sharedB, "前提: 個別も同じ文書インスタンスを使う")
    XCTAssertEqual(sharedB.comparisonPurpose, .diff)
    nextTurn()
    XCTAssertEqual(
      sharedB.comparisonPurpose, .diff, "次ターンでも comparisonPurpose が上書き破壊されない")
    XCTAssertNotNil(sharedB.onHunksChange, "次ターンでも編集追従コールバックが消されない")
  }

  func testClosingAnUnsavedDocumentSharedByHeldListAndSingleRemakesBothFromDisk() throws {
    try repo.write("a.txt", "one\nTWO\nthree\nfour\n")
    try repo.write("b.txt", "alpha\nbeta\n")
    let (tab, _) = tab()
    detachBodyFromChanges(tab)
    let editor = tab.group.editor
    editor.selectScreen(.changes)
    let keyA = id("a.txt", .workingTree)
    let keyB = id("b.txt", .workingTree)
    let list = try editor.showDiffList(.section(.changes), files: [keyA, keyB], lead: nil)
    tab.group.view.editor.layoutSubtreeIfNeeded()
    pumpMain(until: { list.diff(of: keyA)?.content == .ready }, "前提: 一覧の先頭区画が用意される")

    let single = try editor.openDiff(keyA, returnTo: .fixed(.section(.changes)))
    pumpMain(until: { single.content == .ready }, "前提: 個別 diff が揃う")
    let unsaved = try XCTUnwrap(single.document)
    XCTAssertTrue(list.diff(of: keyA)?.document === unsaved, "前提: 保持一覧と個別が同じ文書を共有")
    let surface = try engine(unsaved.surface)
    surface.selectedRange = NSRange(location: 0, length: 0)
    surface.placeView.perform(#selector(NSResponder.insertText(_:)), with: "UNSAVED\n")
    XCTAssertTrue(unsaved.isDirty, "前提: 未保存の編集がある")
    XCTAssertTrue(editor.documents.contains { $0 === unsaved }, "前提: 未保存文書が列に入る")

    editor.close([unsaved.url])
    XCTAssertFalse(editor.documents.contains { $0 === unsaved })
    let remadeSingle = try XCTUnwrap(editor.diff(on: .changes))
    pumpMain(until: { remadeSingle.content == .ready }, "作り直した個別 diff が揃う")
    let freshDoc = try XCTUnwrap(remadeSingle.document)
    XCTAssertFalse(freshDoc === unsaved, "個別は破棄した未保存文書を再利用しない")
    XCTAssertFalse(freshDoc.isDirty, "ディスクの内容で開き直される")
    XCTAssertEqual(bodyText(freshDoc), "one\nTWO\nthree\nfour\n")

    let shown = try editor.showDiffList(.section(.changes), files: [keyA, keyB], lead: nil)
    XCTAssertTrue(shown === list, "保持していた一覧へ戻る")
    pumpMain(until: { list.diff(of: keyA)?.content == .ready }, "戻った一覧の区画が用意し直される")
    let listDoc = try XCTUnwrap(list.diff(of: keyA)?.document)
    XCTAssertFalse(listDoc === unsaved, "戻った一覧も破棄した未保存文書を持たない")
    XCTAssertEqual(bodyText(listDoc), "one\nTWO\nthree\nfour\n")
  }

  func testClosingDiffListReleasesDocumentsHeldOnlyByTheList() throws {
    try repo.write("a.txt", "one\nTWO\nthree\nfour\n")
    let (tab, _) = tab()
    detachBodyFromChanges(tab)
    let editor = tab.group.editor
    editor.selectScreen(.changes)
    let keyA = id("a.txt", .workingTree)
    weak var weakList: EditorDiffList?
    weak var weakDocA: EditorDocument?
    try autoreleasepool {
      let list = try editor.showDiffList(.section(.changes), files: [keyA], lead: nil)
      tab.group.view.editor.layoutSubtreeIfNeeded()
      pumpMain(until: { list.diff(of: keyA)?.content == .ready }, "前提: 区画が用意される")
      weakList = list
      weakDocA = try XCTUnwrap(list.diff(of: keyA)?.document)
      XCTAssertNotNil(weakDocA)
      editor.closeDiff(on: .changes)
    }
    pumpMain(
      until: { weakList == nil && weakDocA == nil },
      "closeDiff / list.close() で一覧と列に無い文書が実解放される")
  }

  func testCollapsingOrRemovingSectionDetachesBeforeTransactionSettles() throws {
    try repo.write("a.txt", "one\nTWO\nthree\nfour\n")
    try repo.write("b.txt", "alpha\nBETA\ngamma\n")
    let (tab, _) = tab()
    detachBodyFromChanges(tab)
    let editor = tab.group.editor
    let pane = tab.group.view.editor

    let docA = try editor.open(repo.url("a.txt"), as: .pinned)
    editor.show(docA)
    pane.layoutSubtreeIfNeeded()
    let docB = try editor.open(repo.url("b.txt"), as: .pinned)
    editor.show(docB)
    pane.layoutSubtreeIfNeeded()

    editor.selectScreen(.changes)
    let keyA = id("a.txt", .workingTree)
    let keyB = id("b.txt", .workingTree)
    let list = try editor.showDiffList(.section(.changes), files: [keyA, keyB], lead: nil)
    pane.layoutSubtreeIfNeeded()
    pumpMain(
      until: {
        list.diff(of: keyA)?.placement == .placed && list.diff(of: keyB)?.placement == .placed
      }, "前提: 2 区画が既配置になる")

    let targetLine = DiffLine(version: .new, line: 2)
    let diffA = try XCTUnwrap(list.diff(of: keyA))
    diffA.lineReveal = (targetLine, .instant)
    list.setCollapsed(true, of: keyA)
    XCTAssertTrue(list.pendingDetach.isEmpty)
    XCTAssertNil(docA.onViewportChange, "settle より前に doc の購読が解かれている")
    XCTAssertEqual(diffA.lineReveal?.line, targetLine, "手放した diff へ settle 経由の reveal が発火しない")

    let diffB = try XCTUnwrap(list.diff(of: keyB))
    diffB.lineReveal = (targetLine, .instant)
    list.setFiles([keyA])
    XCTAssertTrue(list.pendingDetach.isEmpty)
    XCTAssertNil(docB.onViewportChange, "setFiles でも settle より前に doc の購読が解かれている")
    XCTAssertEqual(
      diffB.lineReveal?.line, targetLine, "setFiles で抜けた diff へ settle 経由の reveal が発火しない")
  }

  func testSettingTheFilesKeepsTheStayingFilesAndReleasesTheLeavingOnes() throws {
    let paths = try changedFiles(3)
    let (tab, _) = tab()
    detachBodyFromChanges(tab)
    let list = try openList(tab, paths)
    let keys = paths.map { id($0, .workingTree) }
    pumpMain(until: { keys.allSatisfy { list.diff(of: $0)?.content == .ready } }, "3 区画を用意する")
    try XCTUnwrap(list.header(of: keys[1])).zone(.pressed(DiffHeaderControl.toggle))
    let kept = try XCTUnwrap(list.diff(of: keys[0]))
    openAllFolds(try XCTUnwrap(list.diff(of: keys[2])))
    XCTAssertFalse(list.diff(of: keys[2])?.folding.opened.isEmpty ?? true, "前提: 未変更行を開いた")

    list.setFiles([keys[0], keys[1]])
    XCTAssertEqual(list.files, [keys[0], keys[1]])
    XCTAssertTrue(list.diff(of: keys[0]) === kept, "残るファイルの差分はそのまま")
    XCTAssertTrue(list.isCollapsed(keys[1]), "残るファイルの畳んだ状態はそのまま")
    XCTAssertNil(list.diff(of: keys[2]), "抜けたファイルの差分は手放す")
    XCTAssertNil(list.header(of: keys[2]), "抜けたファイルの見出しは手放す")
    XCTAssertFalse(
      list.stack.visibleSections.contains(AnyHashable(keys[2])), "抜けたファイルの区画は出ない")

    let header = try XCTUnwrap(list.header(of: keys[1]))
    try XCTUnwrap(list.header(of: keys[0])).zone(.pressed(DiffHeaderControl.toggle))
    list.setFiles([keys[2], keys[1]])
    XCTAssertEqual(list.files, [keys[2], keys[1]])
    XCTAssertTrue(list.header(of: keys[1]) === header, "順が替わっても残るファイルの見出しはそのまま")
    XCTAssertTrue(list.isCollapsed(keys[1]), "順が替わっても畳んだ状態はそのまま")
    pumpMain(until: { list.diff(of: keys[2])?.content == .ready }, "戻ったファイルの区画を用意する")
    XCTAssertEqual(list.diff(of: keys[2])?.folding.opened, [], "抜けて戻ったファイルは未変更行を開かずに始まる")
    list.setFiles([keys[1], keys[0]])
    XCTAssertTrue(list.isCollapsed(keys[1]))
    XCTAssertFalse(list.isCollapsed(keys[0]), "畳んだまま抜けて戻ったファイルは初めての状態から始まる")
  }
}
