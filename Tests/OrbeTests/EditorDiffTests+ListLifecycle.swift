import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 一覧の差分の並びの同期手放し（`pendingDetach`）・`close()` 時の後始末・保持一覧と個別の共有未保存文書閉じ直し。
extension EditorDiffTests {
  /// 一覧で区画が `wanted` から外れる（畳む）と、`perform` の外側で同期に `detach` されて文書と `hunkLimit` が戻る。
  /// 直後に一覧を閉じても文書が残留せず、直後に同ファイルの個別 diff を開いて次ターンへ進んでも `hunkLimit` と編集追従が壊れない。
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
    let docA = try XCTUnwrap(list.diff(of: keyA)?.document)
    XCTAssertEqual(docA.hunkLimit, EditorDiff.hunkLimit, "前提: diff 上限が掛かっている")
    XCTAssertTrue(editor.holds(docA), "前提: セッションが文書を保持している")
    XCTAssertTrue(list.diff(of: keyB)?.document === sharedB, "前提: b.txt は同一文書を共有")

    // 1. 畳んで wanted から外れた時点で同期に detach され、次ターンを待たずにセッションから解放される。
    //    直後に一覧を閉じても文書や hunkLimit がリークしない。
    list.setCollapsed(true, of: keyA)
    XCTAssertTrue(list.pendingDetach.isEmpty, "perform の外側で同期に drain 済み")
    XCTAssertEqual(docA.hunkLimit, LineDiff.gutter, "同期にガター上限へ戻る")
    XCTAssertFalse(editor.holds(docA), "開いている列に無い文書は同期に解放される")

    // 2. 共有文書を持つ区画を畳んだ同一ターンに同ファイルの個別 diff を開いても、遅延 detach によるコールバック破壊が起きない。
    list.setCollapsed(true, of: keyB)
    XCTAssertEqual(sharedB.hunkLimit, LineDiff.gutter, "同期に一度ガター上限へ戻る")
    let single = try editor.openDiff(keyB, returnTo: .dynamic(keeping: .section(.changes)))
    XCTAssertTrue(single.document === sharedB, "前提: 個別も同じ文書インスタンスを使う")
    XCTAssertEqual(sharedB.hunkLimit, EditorDiff.hunkLimit)
    nextTurn()
    XCTAssertEqual(sharedB.hunkLimit, EditorDiff.hunkLimit, "次ターンでも hunkLimit が上書き破壊されない")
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
    editor.close(unsaved.url)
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
}
