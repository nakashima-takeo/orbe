import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 一覧の差分の並びの同期手放し（`pendingDetach`）・`close()` 時の後始末・保持一覧と個別の共有未保存文書閉じ直し・ファイルの
/// 列の差し替え（残るファイルの区画の状態は残り、抜けたファイルの状態は手放す。ステージでファイルが抜けても、ほかのファイルの
/// 畳みは戻らない）。
extension EditorDiffTests {
  /// 一覧で区画が `wanted` から外れる（畳む）と、`perform` の外側で同期に `detach` されて文書と `comparisonPurpose` が戻る。
  /// 直後に一覧を閉じても文書が残留せず、直後に同ファイルの個別 diff を開いて次ターンへ進んでも `comparisonPurpose` と編集追従が壊れない。
  func testCollapsingASectionDetachesSynchronouslyWithoutLeakingOrCorruptingReopenedSingle() throws
  {
    try repo.write("a.txt", "one\nTWO\nthree\nfour\n")
    try repo.write("b.txt", "alpha\nbeta\n")
    let (tab, _) = tab()
    detachBodyFromChanges(tab)
    let editor = tab.group.editor
    // b.txt は開いている文書の列にも置き、一覧と個別で同一文書インスタンスを共有させる。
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

    // 1. 畳んで wanted から外れた時点で同期に detach され、comparisonPurpose 復帰とセッションからの実解放が行われる。
    list.setCollapsed(true, of: keyA)
    XCTAssertTrue(list.pendingDetach.isEmpty, "perform のトランザクション内で同期に drain 済み")
    XCTAssertEqual(docA?.comparisonPurpose, .marks, "同期に行の印のための比べへ戻る")
    XCTAssertFalse(editor.holds(try XCTUnwrap(docA)), "開いている列に無い文書はセッションから外れる")
    docA = nil
    pumpMain(until: { weakDocA == nil }, "EditorSession.held にも残らず文書が実解放される")

    // 2. 共有文書を持つ区画を畳んだ同一ターンに同ファイルの個別 diff を開いても、遅延 detach によるコールバック破壊が起きない。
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

  /// 保持一覧と個別 diff が同じ未保存文書を共有している状態で保存せず閉じても（`EditorSession.close(_:)`）、
  /// 一覧を先に作り直してから個別を作り直すことで破棄済み文書を拾わず、個別・戻った一覧ともディスク内容で開き直される。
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

    // 一覧を保持したまま個別 diff を開き、共有する文書へ未保存の編集を加える。
    let single = try editor.openDiff(keyA, returnTo: .fixed(.section(.changes)))
    pumpMain(until: { single.content == .ready }, "前提: 個別 diff が揃う")
    let unsaved = try XCTUnwrap(single.document)
    XCTAssertTrue(list.diff(of: keyA)?.document === unsaved, "前提: 保持一覧と個別が同じ文書を共有")
    let surface = try engine(unsaved.surface)
    surface.selectedRange = NSRange(location: 0, length: 0)
    surface.placeView.perform(#selector(NSResponder.insertText(_:)), with: "UNSAVED\n")
    XCTAssertTrue(unsaved.isDirty, "前提: 未保存の編集がある")
    XCTAssertTrue(editor.documents.contains { $0 === unsaved }, "前提: 未保存文書が列に入る")

    // 保存せず閉じる——保持一覧を先に remake してから個別を remake するため、破棄済み文書を拾って落ちない。
    editor.close([unsaved.url])
    XCTAssertFalse(editor.documents.contains { $0 === unsaved })
    let remadeSingle = try XCTUnwrap(editor.diff(on: .changes))
    pumpMain(until: { remadeSingle.content == .ready }, "作り直した個別 diff が揃う")
    let freshDoc = try XCTUnwrap(remadeSingle.document)
    XCTAssertFalse(freshDoc === unsaved, "個別は破棄した未保存文書を再利用しない")
    XCTAssertFalse(freshDoc.isDirty, "ディスクの内容で開き直される")
    XCTAssertEqual(bodyText(freshDoc), "one\nTWO\nthree\nfour\n")

    // 保持していた一覧へ戻っても、破棄した未保存文書ではなくディスク内容の文書で開き直される。
    let shown = try editor.showDiffList(.section(.changes), files: [keyA, keyB], lead: nil)
    XCTAssertTrue(shown === list, "保持していた一覧へ戻る")
    pumpMain(until: { list.diff(of: keyA)?.content == .ready }, "戻った一覧の区画が用意し直される")
    let listDoc = try XCTUnwrap(list.diff(of: keyA)?.document)
    XCTAssertFalse(listDoc === unsaved, "戻った一覧も破棄した未保存文書を持たない")
    XCTAssertEqual(bodyText(listDoc), "one\nTWO\nthree\nfour\n")
  }

  /// `editor.closeDiff(on: .changes)`（内部で `list.close()` を呼ぶ）で一覧を閉じると、
  /// 開いている文書の列に無い区画の文書と一覧そのものが `EditorSession.held` に残らず実解放される。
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

  /// Files で一度表示してサイズが付いた文書を含む一覧で区画を畳む（`setCollapsed`）または列から外す（`setFiles`）と、
  /// `SurfaceTransactions.settle()` より前に `detach` が完了し、返却済み `DocumentStack` 経由で手放し済み `EditorDiff` へ
  /// `viewportDidChange()`（`revealRequested()`）が誤発火しない。
  func testCollapsingOrRemovingSectionDetachesBeforeTransactionSettles() throws {
    try repo.write("a.txt", "one\nTWO\nthree\nfour\n")
    try repo.write("b.txt", "alpha\nBETA\ngamma\n")
    let (tab, _) = tab()
    detachBodyFromChanges(tab)
    let editor = tab.group.editor
    let pane = tab.group.view.editor

    // Files で両文書を一度表示して各 DocumentStack にサイズを付ける（返却時の mount で settle→announce が走る条件）。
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

    // 1. setCollapsed 経路（#24）: settle より前に detach されるため lineReveal が返却先面へ誤発火・消費されない。
    let targetLine = DiffLine(version: .new, line: 2)
    let diffA = try XCTUnwrap(list.diff(of: keyA))
    diffA.lineReveal = (targetLine, .instant)
    list.setCollapsed(true, of: keyA)
    XCTAssertTrue(list.pendingDetach.isEmpty)
    XCTAssertNil(docA.onViewportChange, "settle より前に doc の購読が解かれている")
    XCTAssertEqual(diffA.lineReveal?.line, targetLine, "手放した diff へ settle 経由の reveal が発火しない")

    // 2. setFiles 経路（#27）: 列から外しても settle より前に detach され、同様に lineReveal が誤発火しない。
    let diffB = try XCTUnwrap(list.diff(of: keyB))
    diffB.lineReveal = (targetLine, .instant)
    list.setFiles([keyA])
    XCTAssertTrue(list.pendingDetach.isEmpty)
    XCTAssertNil(docB.onViewportChange, "setFiles でも settle より前に doc の購読が解かれている")
    XCTAssertEqual(
      diffB.lineReveal?.line, targetLine, "setFiles で抜けた diff へ settle 経由の reveal が発火しない")
  }

  /// ファイルの列を替えると、残るファイルは畳んだ状態と用意した差分を保ち、抜けたファイルは区画の状態と差分を手放す。順が
  /// 替わっても残るファイルの状態は保ち、戻ったファイルは初めての状態から始まる。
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
