import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 「すべての変更」の境界条件（未保存保留・表示不可種別・状態遷移・畳み保持・行ジャンプ・B4 再現）。
extension EditorDiffTests {
  /// 3 層で未保存編集中にファイルがディスクから消えても文書を手放さず、undo で未保存が下りた時点で `MD`（読み取り専用）へ追いつく。
  func testAllChangesKeepsDirtyDocumentUntilUndoAndCatchesUpToMD() throws {
    try repo.write("a.txt", "one\nSTAGED\nthree\nfour\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    let (tab, _) = tab()
    detachBodyFromChanges(tab)
    let document = try tab.group.editor.open(repo.url("a.txt"), as: .pinned)
    let responder = document.surface.placeView
    responder.perform(#selector(NSResponder.insertText(_:)), with: "Z")
    XCTAssertTrue(document.isDirty, "前提: 未保存の編集がある")

    let diff = try tab.group.editor.openDiff(id("a.txt", .allChanges), keeping: nil)
    waitRows(diff, "3 層の並びが届く") { !$0.isEmpty }
    try FileManager.default.removeItem(at: repo.url("a.txt"))
    pumpMain(until: { diff.files.status?.entries["a.txt"]?.unstaged == .deleted }, "ディスクから消えた")
    XCTAssertTrue(diff.document === document, "未保存の間は文書を手放さない")

    tab.group.editor.show(document)
    try XCTUnwrap(responder.undoManager).undo()
    pumpMain(until: { !document.isDirty }, "undo で未保存が下りる")
    tab.group.editor.selectScreen(.changes)
    pumpMain(
      until: { diff.document == nil && diff.middle != nil && diff.content == .ready },
      "未保存解除後に MD の 3 層版へ追いつく")
    XCTAssertEqual(
      try engine(diff.newSurface).presentation.rowBands[DiffStepBand.unstagedCap].trailing?.label
        .text,
      "読み取り専用")
  }

  /// 競合・バイナリ・symlink・非リポジトリディレクトリを `.allChanges` で開くと対応する理由で表示不可になる。
  func testAllChangesReportsUnavailableReasonsForConflictBinarySymlinkAndDirectory() throws {
    // バイナリ・symlink・通常ディレクトリ
    try Data([0xFF, 0xFE, 0x00, 0x01]).write(to: repo.url("bin.dat"))
    try FileManager.default.createSymbolicLink(
      atPath: repo.root + "/link.txt", withDestinationPath: "a.txt")
    try FileManager.default.createDirectory(
      at: repo.url("plaindir"), withIntermediateDirectories: true)
    try repo.write("plaindir/inside.txt", "x\n")

    // マージ競合
    XCTAssertTrue(repo.git(["checkout", "-qb", "side"]).isSuccess)
    try repo.write("a.txt", "one\nSIDE\nthree\nfour\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "side"]).isSuccess)
    XCTAssertTrue(repo.git(["checkout", "-q", "main"]).isSuccess)
    try repo.write("a.txt", "one\nMAIN\nthree\nfour\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "main"]).isSuccess)
    _ = repo.git(["merge", "side"])

    let (tab, _) = tab()
    let conflict = try tab.group.editor.openDiff(id("a.txt", .allChanges), keeping: nil)
    pumpMain(until: { conflict.content == .unavailable(.conflicted) }, "競合中")
    let binary = try tab.group.editor.openDiff(id("bin.dat", .allChanges), keeping: nil)
    pumpMain(until: { binary.content == .unavailable(.notText) }, "バイナリ")
    let symlink = try tab.group.editor.openDiff(id("link.txt", .allChanges), keeping: nil)
    pumpMain(until: { symlink.content == .unavailable(.symlink) }, "シンボリックリンク")
    let dir = try tab.group.editor.openDiff(id("plaindir", .allChanges), keeping: nil)
    pumpMain(until: { dir.content == .unavailable(.directory) }, "非リポジトリディレクトリ")
  }

  /// `MD` のステージ解除で 2 層へ復帰して `middle` を破棄し、`DU` の再ステージで 3 層へ遷移する。
  /// また 3 層で開いた畳みは `index` 更新後も維持され、`requestReveal` で対象行が見える位置へ移動する。
  func testAllChangesMDUnstageDUStageFoldRetentionAndReveal() throws {
    let base = (0..<40).map { "line\($0)" }.joined(separator: "\n") + "\n"
    try repo.write("long.txt", base)
    try repo.write("du.txt", "d0\nd1\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "setup"]).isSuccess)

    // MD → ステージ解除 → 2 層 .revisions 復帰 & middle 破棄
    try repo.write("a.txt", "one\nSTAGED\nthree\nfour\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    try FileManager.default.removeItem(at: repo.url("a.txt"))
    let (tab, _) = tab()
    detachBodyFromChanges(tab)
    let md = try tab.group.editor.openDiff(id("a.txt", .allChanges), keeping: nil)
    waitRows(md, "前提: MD の 2 ステップ") { $0.hasRowBands }
    XCTAssertNotNil(md.middle)
    XCTAssertTrue(repo.git(["restore", "--staged", "a.txt"]).isSuccess)
    pumpMain(
      until: {
        if case .twoWay? = md.appliedPlan, md.isCaughtUp { return true }
        return false
      }, "MD のステージ解除で 2 層 .revisions へ復帰")
    XCTAssertNil(md.middle, "2 層復帰で middle を破棄")

    // DU → git add で 3 層の .staged へ遷移
    XCTAssertTrue(repo.git(["rm", "-q", "du.txt"]).isSuccess)
    try repo.write("du.txt", "w0\nw1\nw2\n")
    let du = try tab.group.editor.openDiff(id("du.txt", .allChanges), keeping: nil)
    waitRows(du, "前提: DU の 2 ステップ") { $0.hasRowBands }
    XCTAssertTrue(repo.git(["add", "du.txt"]).isSuccess)
    pumpMain(
      until: {
        if case .layered(let segs, _)? = du.appliedPlan, du.isCaughtUp {
          return segs.count == 1 && segs[0].kind == .staged
        }
        return false
      }, "DU を git add すると 1 ステップの .staged へ遷移")

    // 畳み保持（HEAD 基準）と 3 層での requestReveal
    var stagedLines = (0..<40).map { "line\($0)" }
    stagedLines[2] = "STAGED2"
    try repo.write("long.txt", stagedLines.joined(separator: "\n") + "\n")
    XCTAssertTrue(repo.git(["add", "long.txt"]).isSuccess)
    var workLines = stagedLines
    workLines[2] = "WORK2"
    try repo.write("long.txt", workLines.joined(separator: "\n") + "\n")
    let longDiff = try tab.group.editor.openDiff(id("long.txt", .allChanges), keeping: nil)
    waitRows(longDiff, "長い 3 層ファイルが開き畳みがある") { $0.hasRowBands && $0.hasFolds }
    openAllFolds(longDiff)
    waitRows(longDiff, "畳みをすべて開いた") { !$0.hasFolds }
    // index を更新しても HEAD が不変なので開いた畳みは維持される
    stagedLines[2] = "STAGED2_B"
    try repo.write("long.txt", stagedLines.joined(separator: "\n") + "\n")
    XCTAssertTrue(repo.git(["add", "long.txt"]).isSuccess)
    try repo.write("long.txt", workLines.joined(separator: "\n") + "\n")
    pumpMain(until: { longDiff.middleSource?.contains("STAGED2_B") == true && longDiff.isCaughtUp })
    XCTAssertFalse(try engine(longDiff.newSurface).rows.hasFolds, "index 更新で開いた畳みが失われない")

    longDiff.requestReveal(DiffLine(version: .new, line: 35))
    let surface = try engine(longDiff.newSurface)
    pumpMain(until: { self.shows(surface, line: 35) }, "3 層で requestReveal(.new) が行 35 を見せる")
  }

  /// 3 層で `index` が差し替わったとき、新しい `index` に `document.hunksBase` が追いつくまで古い底と新 `HEAD`/並びを混ぜず、
  /// 揃った時点で `isCaughtUp` かつ最新の 3 層内容に整合する。
  func testAllChangesWaitsForMatchingIndexBeforeApplyingLayeredRows() throws {
    try repo.write("a.txt", "one\nSTAGE1\nthree\nfour\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    try repo.write("a.txt", "one\nWORK1\nthree\nfour\n")
    let (tab, _) = tab()
    detachBodyFromChanges(tab)
    let diff = try tab.group.editor.openDiff(id("a.txt", .allChanges), keeping: nil)
    waitRows(diff, "初期の 3 層が揃う") { $0.hasRowBands }
    pumpMain(until: { diff.isCaughtUp }, "追いつく")
    let doc = try XCTUnwrap(diff.document)

    // 新しい index へ更新（裏計算と document.hunksBase の両方が揃う必要がある）
    try repo.write("a.txt", "one\nSTAGE2\nthree\nfour\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    try repo.write("a.txt", "one\nWORK2\nthree\nfour\n")
    pumpMain(
      until: {
        diff.isCaughtUp && diff.middleSource == "one\nSTAGE2\nthree\nfour\n"
          && doc.hunksBase == "one\nSTAGE2\nthree\nfour\n"
      }, "新しい index と document.hunksBase が同じ時点で揃う")
    XCTAssertEqual(diff.oldSource, .some("one\ntwo\nthree\nfour\n"))
    XCTAssertTrue(try engine(diff.newSurface).rows.hasRowBands)
  }

  /// `HEAD` が通常ファイル・`index` がサブモジュール・作業ツリーが不在（`TD`）のとき、
  /// 取得自体は正常なので `.unavailable(.failed)`（git から取れない）にならない（B4 再現テスト）。
  func testAllChangesMissingWorktreeWithTextHeadAndSubmoduleIndexIsNotFailed() throws {
    try repo.write("sub", "x\ny\n")
    XCTAssertTrue(repo.git(["add", "sub"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "file sub"]).isSuccess)
    try FileManager.default.removeItem(at: repo.url("sub"))
    try repo.write("sub/t.txt", "t\n")
    for args in [
      ["-C", "sub", "init", "-q", "-b", "main"], ["-C", "sub", "add", "t.txt"],
      ["-C", "sub", "-c", "user.email=t@e", "-c", "user.name=t", "commit", "-qm", "t"],
    ] {
      XCTAssertTrue(repo.git(args).isSuccess, "\(args)")
    }
    XCTAssertTrue(repo.git(["add", "sub"]).isSuccess)
    try FileManager.default.removeItem(at: repo.url("sub"))

    let (tab, _) = tab()
    let diff = try tab.group.editor.openDiff(id("sub", .allChanges), keeping: nil)
    pumpMain(until: { diff.content != .loading }, "解決が終わる")
    XCTExpectFailure(
      "B4: EditorDiffAllChanges.resolveMissing に (.text, .submodule) ケースが欠落し .unavailable(.failed) に落ちる"
    ) {
      XCTAssertEqual(diff.content, .ready, "HEAD=.text, index=.submodule, worktree=.missing は表示可能")
    }
  }
}
