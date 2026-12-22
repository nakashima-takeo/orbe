import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 「すべての変更」におけるサブモジュール解決経路（通常・`-dirty`・入れ子コミット追従・3 層統一・ファイル⇄サブモジュール置換）。
extension EditorDiffTests {
  /// 通常のサブモジュール（`HEAD == index`）では `-dirty` と入れ子の連続コミット（親の status 不変でも
  /// 入れ子 git dir 通知だけで追従）を 2 層で正しく反映する。
  func testAllChangesSubmoduleFollowsDirtyAndNestedCommits() throws {
    try repo.addSubmodule("sub")
    let commitA = subHead("sub")
    try repo.write("sub/t.txt", "dirty\n")
    let (tab, _) = tab()
    detachBodyFromChanges(tab)
    let files = RootFiles.shared(for: repo.root)
    let recorder = RootFilesTests.Recorder()
    files.addObserver(recorder)
    addTeardownBlock { @MainActor in files.removeObserver(recorder) }

    let diff = try tab.group.editor.openDiff(id("sub", .allChanges))
    pumpMain(
      until: { self.text(diff.newRevision) == EditorDiff.subproject(commitA, dirty: true) },
      "-dirty が反映される")
    XCTAssertEqual(diff.oldSource, .some(EditorDiff.subproject(commitA)))
    XCTAssertNil(diff.middle)
    XCTAssertTrue(recorder.settles(counting: \.watchNotifications), "前提: 初期通知が出尽くす")

    // 1 回目のコミットで clean な commitB へ追従し、続けて空コミットしても入れ子 git dir 通知で commitC へ追従する。
    XCTAssertTrue(repo.git(["-C", "sub", "commit", "-qam", "B"]).isSuccess)
    let commitB = subHead("sub")
    pumpMain(until: { self.text(diff.newRevision) == EditorDiff.subproject(commitB) }, "B へ追従")
    XCTAssertTrue(repo.git(["-C", "sub", "commit", "-q", "--allow-empty", "-m", "C"]).isSuccess)
    let commitC = subHead("sub")
    pumpMain(
      until: { self.text(diff.newRevision) == EditorDiff.subproject(commitC) },
      "親 status 不変の連続空コミットでも C へ追従")
  }

  /// サブモジュールの 3 層統一——`A → B → B` は 1 ステップ、`A → B → C`・`A → B → A` は 2 ステップ連結となり、
  /// `HEAD == index` の 2 層 `.revisions` へ戻った時点で `middle` を解放する。
  func testAllChangesUnifiesSubmoduleThreeWayAndDropsMiddleOnTwoWayReturn() throws {
    try repo.addSubmodule("sub")
    let commitA = subHead("sub")
    let commitB = try commitInSub("sub", message: "B")
    XCTAssertTrue(repo.git(["add", "sub"]).isSuccess)

    let (tab, _) = tab()
    detachBodyFromChanges(tab)
    let diff = try tab.group.editor.openDiff(id("sub", .allChanges))
    // 1. A → B → B: index == worktree なので 1 ステップ（.staged、帯なし、middle なし）
    pumpMain(
      until: {
        if case .layered(let layers, _)? = diff.applied?.plan, diff.isCaughtUp {
          return layers.segments.count == 1 && layers.segments[0].kind == .staged
        }
        return false
      }, "A → B → B は 1 ステップ .staged")
    XCTAssertNil(diff.middle)
    XCTAssertEqual(diff.oldSource, .some(EditorDiff.subproject(commitA)))
    XCTAssertEqual(text(diff.newRevision), EditorDiff.subproject(commitB))

    // 2. A → B → C: 3 コミット異なるため 2 ステップ連結
    let commitC = try commitInSub("sub", message: "C")
    pumpMain(
      until: {
        self.text(diff.newRevision) == EditorDiff.subproject(commitC)
          && diff.middleSource == EditorDiff.subproject(commitB) && diff.isCaughtUp
      }, "A → B → C は 2 ステップ連結")
    XCTAssertTrue(try engine(diff.newSurface).rows.hasRowBands)

    // 3. A → B → A: ステージ済み変更が消えず 2 ステップ連結を保つ
    XCTAssertTrue(repo.git(["-C", "sub", "checkout", "-q", commitA]).isSuccess)
    pumpMain(
      until: { self.text(diff.newRevision) == EditorDiff.subproject(commitA) && diff.isCaughtUp },
      "A → B → A でもステージ済み変更が消えず 2 ステップ連結")
    XCTAssertEqual(diff.middleSource, EditorDiff.subproject(commitB))
    XCTAssertTrue(try engine(diff.newSurface).rows.hasRowBands)

    // 4. ステージ解除で HEAD=A == index=A、作業ツリーも B へ戻せば非同期 2 層 .revisions になり middle が解放される。
    XCTAssertTrue(repo.git(["restore", "--staged", "sub"]).isSuccess)
    XCTAssertTrue(repo.git(["-C", "sub", "checkout", "-q", commitB]).isSuccess)
    pumpMain(
      until: {
        if case .twoWay? = diff.applied?.plan, diff.isCaughtUp { return true }
        return false
      }, "HEAD == index で非同期 2 層 .revisions へ遷移")
    XCTAssertNil(diff.middle, "2 層遷移後に middle がリーク残留しない")
  }

  /// サブモジュール → 通常ファイル置換（2 層・3 層・通常ディレクトリ化時の表示不可）と、
  /// 通常ファイル → サブモジュール置換（2 層・3 層・`unstagedReplaces == true` の両経路）が `.allChanges` で正しく解決される。
  func testAllChangesHandlesSubmoduleFileTypeSwaps() throws {
    try repo.addSubmodule("sub")
    let commitA = subHead("sub")
    let (tab, _) = tab()
    detachBodyFromChanges(tab)

    // 1. サブモジュール → 通常ファイル置換（HEAD == index == .submodule → .documentReplacing）
    try FileManager.default.removeItem(at: repo.url("sub"))
    try repo.write("sub", "f1\nf2\n")
    let subToFile = try tab.group.editor.openDiff(id("sub", .allChanges))
    waitRows(subToFile, "サブモジュール→ファイル 2 層丸ごと置換") { self.removedLines($0) == [0] }
    XCTAssertNotNil(subToFile.document, "新しい側は編集可能な文書")
    XCTAssertEqual(subToFile.oldSource, .some(EditorDiff.subproject(commitA)))
    XCTAssertNil(subToFile.middle)

    // 通常ファイルをステージしてさらに編集すると HEAD=.submodule, index=.text, work=.text の 3 層 2 ステップになる。
    XCTAssertTrue(repo.git(["add", "sub"]).isSuccess)
    try repo.write("sub", "f1\nF2\n")
    pumpMain(
      until: { subToFile.middleSource == "f1\nf2\n" && subToFile.isCaughtUp },
      "サブモジュール→ファイル置換のステージ後編集は 3 層 2 ステップ")
    XCTAssertTrue(try engine(subToFile.newSurface).rows.hasRowBands)

    // HEAD=.submodule, index=.text の状態で作業ツリーが .git 無しの通常ディレクトリ（TD）になれば表示不可（架空の 3 層を作らない）。
    try FileManager.default.removeItem(at: repo.url("sub"))
    try repo.write("sub/plain.txt", "plain\n")
    pumpMain(
      until: { subToFile.content == .unavailable(.directory) },
      "HEAD がサブモジュールでも index がテキストなら通常ディレクトリは表示不可")

    // 2. 通常ファイル → サブモジュール置換（HEAD == index == .text → .revisionsReplacing）
    let nested = try makeStandaloneRepo("nested-swap")
    try FileManager.default.removeItem(at: repo.url("a.txt"))
    try FileManager.default.moveItem(atPath: nested, toPath: repo.root + "/a.txt")
    let c1 = subHead("a.txt")
    let fileToSub = try tab.group.editor.openDiff(id("a.txt", .allChanges))
    pumpMain(
      until: {
        self.text(fileToSub.newRevision) == EditorDiff.subproject(c1) && fileToSub.isCaughtUp
      }, "ファイル→サブモジュール 2 層丸ごと置換")
    XCTAssertNil(fileToSub.document)
    XCTAssertEqual(fileToSub.oldSource, .some("one\ntwo\nthree\nfour\n"))
    XCTAssertEqual(fileToSub.revisionHunks, [LineHunk(old: 0..<5, new: 0..<1)])

    // ステージして中で新コミットすると HEAD=.text, index=.submodule(c1), work=.submodule(c2) の 3 層 2 ステップになる。
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    let c2 = try commitInSub("a.txt", message: "c2")
    pumpMain(
      until: {
        self.text(fileToSub.newRevision) == EditorDiff.subproject(c2)
          && fileToSub.middleSource == EditorDiff.subproject(c1) && fileToSub.isCaughtUp
      }, "ファイル→サブモジュール置換のステージ後コミットは 3 層 2 ステップ")
    XCTAssertTrue(try engine(fileToSub.newSurface).rows.hasRowBands)
  }

  /// 3 層の下段ファイル⇄サブモジュール丸ごと置換（`unstagedReplaces == true`）の 2 経路——
  /// `HEAD=.text, index=.submodule, work=.document`（右面編集追従含む）と
  /// `HEAD=.text(v1), index=.text(v2), work=.submodule`（裏計算経路）——を検証する。
  func testAllChangesHandlesUnstagedSubmoduleFileTypeSwaps() throws {
    let (tab, _) = tab()
    detachBodyFromChanges(tab)

    // 1. HEAD=.text, index=.submodule(c1), work=.document（.layeredDocument の unstagedReplaces == true と右面編集追従）
    let nested = try makeStandaloneRepo("nested-unstaged-doc")
    try FileManager.default.removeItem(at: repo.url("a.txt"))
    try FileManager.default.moveItem(atPath: nested, toPath: repo.root + "/a.txt")
    let c1 = subHead("a.txt")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    try FileManager.default.removeItem(at: repo.url("a.txt"))
    try repo.write("a.txt", "reverted1\nreverted2\n")
    let docSwap = try tab.group.editor.openDiff(id("a.txt", .allChanges))
    pumpMain(
      until: {
        docSwap.document != nil && docSwap.middleSource == EditorDiff.subproject(c1)
          && docSwap.isCaughtUp
      }, "HEAD=.text, index=.submodule, work=.document は baseline なしでも 3 層文書へ解決される")
    XCTAssertTrue(try engine(docSwap.newSurface).rows.hasRowBands)
    try XCTUnwrap(docSwap.document).surface.replaceAll(with: "reverted1\nreverted2\nreverted3\n")
    pumpMain(
      until: { docSwap.applied?.plan.newSide.lines == 4 },
      "unstagedReplaces == true の 3 層文書は本文編集で並びが即追従する")

    // 2. HEAD=.text(v1), index=.text(v2), work=.submodule（.layeredRevisions の unstagedReplaces == true・裏計算経路）
    try repo.write("swap.txt", "v1\nline2\n")
    XCTAssertTrue(repo.git(["add", "swap.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "swap base"]).isSuccess)
    try repo.write("swap.txt", "v2\nline2\n")
    XCTAssertTrue(repo.git(["add", "swap.txt"]).isSuccess)
    let nestedSwap = try makeStandaloneRepo("nested-unstaged-sub")
    try FileManager.default.removeItem(at: repo.url("swap.txt"))
    try FileManager.default.moveItem(atPath: nestedSwap, toPath: repo.root + "/swap.txt")
    let cb = subHead("swap.txt")
    let revSwap = try tab.group.editor.openDiff(id("swap.txt", .allChanges))
    pumpMain(
      until: {
        revSwap.content == .ready && revSwap.isCaughtUp
          && self.text(revSwap.newRevision) == EditorDiff.subproject(cb)
      }, "HEAD=.text, index=.text, work=.submodule が 3 層版で解決される")
    XCTAssertNil(revSwap.document)
    XCTAssertEqual(revSwap.oldSource, .some("v1\nline2\n"))
    XCTAssertEqual(revSwap.middleSource, "v2\nline2\n")
    XCTAssertTrue(try engine(revSwap.newSurface).rows.hasRowBands)
    XCTAssertEqual(
      try engine(revSwap.newSurface).presentation.rowBands[DiffStepBand.unstagedCap].trailing?.label
        .text,
      "読み取り専用")
  }

  private func subHead(_ path: String) -> String {
    repo.git(["-C", path, "rev-parse", "HEAD"]).stdoutText
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private func commitInSub(_ path: String, message: String) throws -> String {
    XCTAssertTrue(
      repo.git([
        "-C", path, "-c", "user.email=t@e", "-c", "user.name=t", "commit", "-q",
        "--allow-empty", "-m", message,
      ]).isSuccess)
    return subHead(path)
  }

  private func makeStandaloneRepo(_ suffix: String) throws -> String {
    let dir = repo.dir.path + "-\(suffix)"
    for args in [
      ["init", "-q", "-b", "main", dir],
      [
        "-C", dir, "-c", "user.email=t@e", "-c", "user.name=t", "commit", "-q",
        "--allow-empty", "-m", "init",
      ],
    ] {
      XCTAssertTrue(repo.git(args).isSuccess, "\(args)")
    }
    return dir
  }
}
