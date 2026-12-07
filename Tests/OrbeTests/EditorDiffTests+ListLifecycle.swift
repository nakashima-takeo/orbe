import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 一覧の差分の並びの同期手放し（`pendingDetach`）と `close()` 時の後始末。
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
}
