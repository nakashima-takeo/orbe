import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 「すべての変更」の非同期・動的遷移（時点整合・intent-to-add の `2 .R`/`1 .D`・無視削除の動的遷移とコミット・`dismiss()` 裏計算抑止）。
extension EditorDiffTests {
  /// 3 層で `index` が差し替わったとき、`stagedHunks` の裏計算が終わっても `document.hunksBase` が新しい `index` に
  /// 追いつくまでは `pending == true` のまま古い `HEAD`・`index`・並び計画を混ぜずに待ち、追いついた時点で適用する。
  func testAllChangesWaitsForMatchingIndexBeforeApplyingLayeredRows() throws {
    let head1 = "one\ntwo\nthree\nfour\n"
    let index1 = "one\nSTAGE1\nthree\nfour\n"
    let head2 = "one\nHEAD2\nTHREE2\nfour\n"
    let index2 = "one\nSTAGE2\nTHREE2\nfour\n"
    try repo.write("a.txt", "one\nWORK1\nthree\nfour\n")
    let surfaces = EditorSurfaces(queriesRoot: nil)
    let surface = try XCTUnwrap(surfaces.make())
    let doc = EditorDocument(
      url: repo.url("a.txt"), contents: try EditorDocument.read(repo.url("a.txt")),
      surface: surface, registry: surfaces.registry)
    doc.baseline = index1
    XCTAssertTrue(doc.waitUntilCaughtUp(), "前提: 初期 index1 の行差分が揃う")

    let source = StubLayeredSource(
      document: doc,
      resolution: .layeredDocument(EditorDiff.LayeredDocument(head: head1, index: index1)))
    let diff = EditorDiff(id: id("a.txt", .allChanges), source: source, surfaces: surfaces)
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

  /// intent-to-add の未ステージ rename（`2 .R`。元ファイルがテキストでもバイナリでも）は元パスの `HEAD` を誤参照せず
  /// 2 層未ステージ追加として開き、作成後に作業ツリーから削除された intent-to-add（`1 .D`）は `.unavailable(.nowhere)` になる。
  func testAllChangesHandlesIntentToAddRenameAndDeletedIntentToAdd() throws {
    let sharedBody = (0..<10).map { "shared-line-\($0)-padding-for-git-rename-detection\n" }
      .joined()
    try repo.write("origin.txt", "line1\nline2\nline3\nline4\n")
    try Data([0x00, 0x01, 0xFF, 0xFE, 0x0A] + Array(sharedBody.utf8))
      .write(to: repo.url("origin.bin"))
    XCTAssertTrue(repo.git(["add", "origin.txt", "origin.bin"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "origins"]).isSuccess)

    // 1. テキストの mv + git add -N（porcelain v2: `2 .R`）
    try FileManager.default.moveItem(at: repo.url("origin.txt"), to: repo.url("moved.txt"))
    XCTAssertTrue(repo.git(["add", "-N", "moved.txt"]).isSuccess)

    // 2. バイナリ元ファイルと高類似なテキストへの mv + git add -N（porcelain v2: `2 .R`）
    try FileManager.default.removeItem(at: repo.url("origin.bin"))
    try repo.write("moved_from_bin.txt", "header\n" + sharedBody)
    XCTAssertTrue(repo.git(["add", "-N", "moved_from_bin.txt"]).isSuccess)

    // 3. git add -N の後に作業ツリーから削除（porcelain v2: `1 .D`、実 HEAD 不在）
    try repo.write("gone_ita.txt", "temp\n")
    XCTAssertTrue(repo.git(["add", "-N", "gone_ita.txt"]).isSuccess)
    try FileManager.default.removeItem(at: repo.url("gone_ita.txt"))

    let (tab, _) = tab()
    detachBodyFromChanges(tab)

    let moved = try tab.group.editor.openDiff(id("moved.txt", .allChanges))
    pumpMain(until: { moved.isCaughtUp && moved.content == .ready }, "2 .R（テキスト元）が追いつく")
    XCTAssertEqual(moved.files.status?.entries["moved.txt"]?.unstaged, .renamed, "前提: 2 .R")
    guard case .twoWay? = moved.appliedPlan else {
      return XCTFail("2 .R は 2 層未ステージ追加: \(String(describing: moved.appliedPlan))")
    }
    XCTAssertEqual(moved.oldSource, .some(nil), "未ステージ rename では元パスの HEAD を引かない")
    XCTAssertNil(moved.middle)
    XCTAssertNotNil(moved.document)
    XCTAssertFalse(try engine(moved.newSurface).rows.hasRowBands)

    let movedBin = try tab.group.editor.openDiff(id("moved_from_bin.txt", .allChanges))
    pumpMain(until: { movedBin.isCaughtUp && movedBin.content == .ready }, "2 .R（バイナリ元）も表示可能")
    XCTAssertEqual(
      movedBin.files.status?.entries["moved_from_bin.txt"]?.unstaged, .renamed, "前提: バイナリ元の 2 .R")
    XCTAssertEqual(movedBin.oldSource, .some(nil))
    XCTAssertNil(movedBin.middle)
    XCTAssertNotNil(movedBin.document)

    let gone = try tab.group.editor.openDiff(id("gone_ita.txt", .allChanges))
    pumpMain(until: { gone.content == .unavailable(.nowhere) }, "削除済み intent-to-add は nowhere")
    XCTAssertEqual(gone.files.status?.entries["gone_ita.txt"]?.unstaged, .deleted, "前提: 1 .D")
    XCTAssertNil(gone.middle)
  }

  /// `.gitignore` 対象ファイルを追跡編集状態で開いたまま `git rm --cached`（`false → true`）→ `.gitignore` 解除で `DU` 復帰
  /// （`true → false`）→ 再び無視削除してから `git commit` しても、コミット後の非同期撤去前に無視ファイル実体が開かれない。
  func testAllChangesDynamicallyTransitionsIgnoredRemovalAndNeverOpensIgnoredFileOnCommit() throws {
    try repo.write("ign.txt", "secret-0\nsecret-1\n")
    try repo.write(".gitignore", "ign.txt\n")
    XCTAssertTrue(repo.git(["add", "-f", "ign.txt", ".gitignore"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "track ignored"]).isSuccess)
    try repo.write("ign.txt", "secret-0\nsecret-edited\n")

    let (tab, _) = tab()
    detachBodyFromChanges(tab)
    let diff = try tab.group.editor.openDiff(id("ign.txt", .allChanges))
    waitRows(diff, "追跡編集中は文書を開いて 2 層差分を出す") { !$0.isEmpty }
    XCTAssertNotNil(diff.document, "前提: 初期は wasIgnoredRemoval == false で文書を持つ")

    // 1. false → true: 開いたまま git rm --cached すると文書を手放して作業ツリー不在の 3 層ステージ済み削除へ遷移する。
    XCTAssertTrue(repo.git(["rm", "--cached", "-q", "ign.txt"]).isSuccess)
    pumpMain(
      until: {
        guard diff.document == nil, diff.newRevisionSide.isAbsent, diff.content == .ready,
          diff.isCaughtUp, case .layered(let segs, _)? = diff.appliedPlan
        else { return false }
        return segs.count == 1 && segs[0].kind == .staged
      }, "git rm --cached で無視削除へ動的遷移して文書を閉じる")
    XCTAssertNil(diff.middle)

    // 2. true → false: .gitignore から外すと DU エントリが立ち、文書を開き直して 3 層 DU へ復帰する。
    try repo.write(".gitignore", "")
    pumpMain(
      until: { diff.document != nil && diff.content == .ready && diff.isCaughtUp },
      ".gitignore 解除で DU へ復帰し文書を開き直す")
    XCTAssertTrue(try engine(diff.newSurface).rows.hasRowBands, "DU は 3 層 2 ステップ")

    // 3. 再び無視削除（document == nil）に戻してからコミットしても、entries[path] == nil で文書が開かれない。
    try repo.write(".gitignore", "ign.txt\n")
    pumpMain(
      until: { diff.document == nil && diff.newRevisionSide.isAbsent && diff.isCaughtUp },
      "再び無視削除へ戻る")
    XCTAssertTrue(repo.git(["commit", "-qm", "remove ignored"]).isSuccess)
    pumpMain(
      until: {
        diff.files.status?.entries["ign.txt"] == nil && diff.content == .unavailable(.nowhere)
      }, "コミット後に entries から消えても無視ファイルを開かず nowhere になる")
    XCTAssertNil(diff.document, "コミット後に無視ファイルの実体を開いて露出しない")
    XCTAssertFalse(
      tab.group.editor.heldDocuments.contains { $0.url.lastPathComponent == "ign.txt" },
      "セッションにも無視ファイルの文書が開かれない")
  }

  /// 3 層版の行差分を裏計算中に `dismiss()` すると、裏計算完了後に非表示のまま面生成・`carried` 破損・
  /// `onPresentationChange` 誤発火が起きず、再 `present(.side)` で新しい 3 層差分へ正常に到達する。
  func testDismissClearsInFlightLayeredRevisionComputationWithoutStalePresentation() throws {
    let surfaces = EditorSurfaces(queriesRoot: nil)
    let baseLines = (0..<20).map { "line \($0)" }
    let headText = baseLines.joined(separator: "\n") + "\n"
    let small = EditorDiff.LayeredRevisions(
      head: headText, index: "head0\n" + headText, worktree: "work0\n" + headText)
    let source = StubLayeredSource(document: nil, resolution: .layeredRevisions(small))
    let diff = EditorDiff(id: id("a.txt", .allChanges), source: source, surfaces: surfaces)
    diff.isListed = true
    defer { diff.dismiss() }

    var presentationChanges = 0
    diff.onPresentationChange = { presentationChanges += 1 }
    diff.present(.side)
    pumpMain(
      until: {
        diff.content == .ready && diff.placement == .placed && diff.oldSurface != nil
          && diff.newRevisionSurface != nil
      }, "並列の 3 層版 diff が既配置まで揃う")

    // HEAD を保ったまま次の 3 層版へ切り替えて裏計算を走らせ、完了前に同一ターンで dismiss() する。
    let nextIndex =
      baseLines.enumerated().map { $0.offset.isMultiple(of: 2) ? "idx \($0.offset)" : $0.element }
      .joined(separator: "\n") + "\n"
    let nextWork =
      baseLines.enumerated().map { $0.offset.isMultiple(of: 3) ? "wrk \($0.offset)" : $0.element }
      .joined(separator: "\n") + "\n"
    let nextSpec = EditorDiff.LayeredRevisions(head: headText, index: nextIndex, worktree: nextWork)
    source.resolution = .layeredRevisions(nextSpec)
    source.onChange?(.material)
    XCTAssertEqual(diff.layeredRevisionsComputing, nextSpec, "前提: 3 層版の裏計算が進行中")

    let surfaceBeforeDismiss = diff.newRevisionSurface
    diff.dismiss()
    XCTAssertNil(diff.layeredRevisionsComputing, "dismiss で裏計算の受け取りを止める")
    presentationChanges = 0

    // 同じ規模の裏計算が確実に完了するまで待ち、非表示中の副作用が無いことを確かめる。
    let limit = EditorDiff.hunkLimit
    var done = false
    Task.detached(priority: .userInitiated) {
      _ = DiffRows.hunks(old: TextRope(headText), new: TextRope(nextIndex), limit: limit)
      _ = DiffRows.hunks(old: TextRope(nextIndex), new: TextRope(nextWork), limit: limit)
      await MainActor.run { done = true }
    }
    pumpMain(until: { done }, "対照の裏計算が終わる")
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    XCTAssertEqual(presentationChanges, 0, "非表示中に onPresentationChange が誤発火しない")
    XCTAssertNil(diff.oldSurface, "非表示のまま古い側の面を生成しない")
    XCTAssertTrue(diff.newRevisionSurface === surfaceBeforeDismiss, "非表示のまま新しい側の面を作り直さない")
    XCTAssertNil(diff.carried, "非表示のまま carriedAnchor を誤変換しない")

    // 再表示すれば永久 .loading にならず新しい 3 層版へ追いつく。
    diff.present(.side)
    pumpMain(
      until: {
        !diff.pending && diff.middleSource == nextIndex && diff.oldSurface != nil
          && diff.newRevisionSurface !== surfaceBeforeDismiss
      }, "再表示で新しい 3 層版が正常に揃う")
  }
}

/// 時点整合・裏計算テスト用の切替可能な 3 層出どころ（本物の `EditorDocument` とも組み合わせ可能）。
@MainActor
private final class StubLayeredSource: EditorDiffSource {
  var onChange: ((EditorDiff.SourceChange) -> Void)?
  let document: EditorDocument?
  var resolution: EditorDiff.Resolution
  var isCaughtUp: Bool { true }

  init(document: EditorDocument?, resolution: EditorDiff.Resolution) {
    self.document = document
    self.resolution = resolution
  }

  func resolve() -> EditorDiff.Resolution { resolution }
}
