import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 「すべての変更」の境界条件（未保存保留・表示不可種別・状態遷移・畳み保持・行ジャンプ・index 更新同期・サブモジュール 3 層）。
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

    let diff = try tab.group.editor.openDiff(id("a.txt", .allChanges))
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
    let conflict = try tab.group.editor.openDiff(id("a.txt", .allChanges))
    pumpMain(until: { conflict.content == .unavailable(.conflicted) }, "競合中")
    let binary = try tab.group.editor.openDiff(id("bin.dat", .allChanges))
    pumpMain(until: { binary.content == .unavailable(.notText) }, "バイナリ")
    let symlink = try tab.group.editor.openDiff(id("link.txt", .allChanges))
    pumpMain(until: { symlink.content == .unavailable(.symlink) }, "シンボリックリンク")
    let dir = try tab.group.editor.openDiff(id("plaindir", .allChanges))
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
    let md = try tab.group.editor.openDiff(id("a.txt", .allChanges))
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
    let du = try tab.group.editor.openDiff(id("du.txt", .allChanges))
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
    let longDiff = try tab.group.editor.openDiff(id("long.txt", .allChanges))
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

  /// 3 層で `index` が差し替わったとき、`stagedHunks` の裏計算が終わっても `document.hunksBase` が新しい `index` に
  /// 追いつくまでは `pending == true` のまま古い `HEAD`・`index`・並び計画を混ぜずに待ち、追いついた時点で適用する。
  func testAllChangesWaitsForMatchingIndexBeforeApplyingLayeredRows() throws {
    let head1 = "one\ntwo\nthree\nfour\n"
    let index1 = "one\nSTAGE1\nthree\nfour\n"
    let head2 = "one\nHEAD2\nTHREE2\nfour\n"
    let index2 = "one\nSTAGE2\nTHREE2\nfour\n"
    try repo.write("a.txt", "one\nWORK1\nthree\nfour\n")
    let (tab, _) = tab()
    detachBodyFromChanges(tab)
    let doc = try tab.group.editor.open(repo.url("a.txt"), as: .pinned)
    doc.baseline = index1
    XCTAssertTrue(doc.waitUntilCaughtUp(), "前提: 初期 index1 の行差分が揃う")

    let source = StubLayeredSource(
      document: doc,
      resolution: .layeredDocument(EditorDiff.LayeredDocument(head: head1, index: index1)))
    let diff = EditorDiff(
      id: id("a.txt", .allChanges), source: source, surfaces: tab.group.editor.surfaces)
    defer { diff.dismiss() }
    diff.present(.inline)
    pumpMain(
      until: { !diff.pending && diff.middleSource == index1 && diff.appliedPlan != nil },
      "初期の 3 層が揃う")
    let planBefore = diff.appliedPlan

    // 新しい HEAD/index へ切り替えて stagedHunks の裏計算だけ先に完了させ、doc.hunksBase != index2 の途中状態を検証する。
    source.resolution = .layeredDocument(EditorDiff.LayeredDocument(head: head2, index: index2))
    source.onChange?(.material)
    pumpMain(
      until: { diff.stagedHunksCache?.texts == EditorDiff.SideTexts(old: head2, new: index2) },
      "新しい index2 の stagedHunks 裏計算が完了する")
    XCTAssertTrue(diff.pending, "hunksBase が新しい index2 に追いつくまで pending のまま待つ")
    XCTAssertEqual(diff.oldSource, .some(head1), "追いつく前に新しい HEAD を混ぜない")
    XCTAssertEqual(diff.middleSource, index1, "追いつく前に新しい index へ差し替えない")
    XCTAssertEqual(diff.appliedPlan, planBefore, "追いつく前に並び計画を差し替えない")

    // doc.baseline を新しい index2 へ揃えると、hunksBase 一致で新しい 3 層へ切り替わる。
    doc.baseline = index2
    pumpMain(
      until: { !diff.pending && diff.middleSource == index2 && doc.hunksBase == index2 },
      "hunksBase が追いついた時点で新しい 3 層が適用される")
    XCTAssertEqual(diff.oldSource, .some(head2))
    XCTAssertNotEqual(diff.appliedPlan, planBefore)
    XCTAssertTrue(try engine(diff.newSurface).rows.hasRowBands)
  }

  /// `HEAD` が通常ファイル・`index` がサブモジュール・作業ツリーが不在（`TD`）のとき、
  /// `HEAD` の削除差分として表示可能（`.ready`）に解決される。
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
    let diff = try tab.group.editor.openDiff(id("sub", .allChanges))
    pumpMain(until: { diff.content != .loading }, "解決が終わる")
    XCTAssertEqual(diff.content, .ready, "HEAD=.text, index=.submodule, worktree=.missing は表示可能")
    XCTAssertEqual(diff.oldSource, .some("x\ny\n"))
    XCTAssertTrue(diff.newRevisionSide.isAbsent)
    XCTAssertNotNil(diff.middle, "HEAD != index なので 3 層として中間サブモジュールを保持する")
  }

  /// `git add -N`（intent-to-add）は 2 層の未ステージ追加、`.gitignore` 対象の `git rm --cached` は
  /// ディスク実体を開かず作業ツリー不在の 2 層削除として扱う。
  func testAllChangesHandlesIntentToAddAndIgnoredCachedRemovalAsTwoWay() throws {
    try repo.write("ign.txt", "i0\ni1\n")
    try repo.write(".gitignore", "ign.txt\n")
    XCTAssertTrue(repo.git(["add", "-f", "ign.txt", ".gitignore"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "ign"]).isSuccess)

    // git add -N: index 空 blob をステージ済み変更として 2 ステップ連結にしない。
    try repo.write("intent.txt", "a\nb\n")
    XCTAssertTrue(repo.git(["add", "-N", "intent.txt"]).isSuccess)
    // .gitignore 対象の git rm --cached: ディスクに実ファイルが残っていても作業ツリー不在の 2 層削除。
    XCTAssertTrue(repo.git(["rm", "--cached", "-q", "ign.txt"]).isSuccess)

    let (tab, _) = tab()
    let intent = try tab.group.editor.openDiff(id("intent.txt", .allChanges))
    pumpMain(until: { intent.isCaughtUp }, "intent-to-add が追いつく")
    guard case .twoWay? = intent.appliedPlan else {
      return XCTFail("intent-to-add は 2 層: \(String(describing: intent.appliedPlan))")
    }
    XCTAssertNotNil(intent.document)
    XCTAssertNil(intent.middle)
    XCTAssertFalse(try engine(intent.newSurface).rows.hasRowBands)

    let ignored = try tab.group.editor.openDiff(id("ign.txt", .allChanges))
    pumpMain(until: { ignored.isCaughtUp }, "ignored 削除が追いつく")
    guard case .twoWay? = ignored.appliedPlan else {
      return XCTFail(
        "ignored の git rm --cached は 2 層削除: \(String(describing: ignored.appliedPlan))")
    }
    XCTAssertNil(ignored.document, "無視されたディスク実体を開かない")
    XCTAssertNil(ignored.middle)
    XCTAssertTrue(ignored.newRevisionSide.isAbsent)
    XCTAssertEqual(ignored.oldSource, .some("i0\ni1\n"))
  }
}

/// 時点整合テスト用の切替可能な 3 層出どころ（本物の `EditorDocument` と組み合わせて非決定的な到着順を切り離す）。
@MainActor
private final class StubLayeredSource: EditorDiffSource {
  var onChange: ((EditorDiff.SourceChange) -> Void)?
  let document: EditorDocument?
  var resolution: EditorDiff.Resolution
  var isCaughtUp: Bool { true }

  init(document: EditorDocument, resolution: EditorDiff.Resolution) {
    self.document = document
    self.resolution = resolution
  }

  func resolve() -> EditorDiff.Resolution { resolution }
}
