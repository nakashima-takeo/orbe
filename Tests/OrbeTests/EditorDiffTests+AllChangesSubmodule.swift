import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorDiffTests {
  func testAllChangesUnifiesSubmoduleThreeWayAndDropsMiddleOnTwoWayReturn() throws {
    try repo.addSubmodule("sub")
    let commitA = subHead("sub")
    let commitB = try commitInSub("sub", message: "B")
    XCTAssertTrue(repo.git(["add", "sub"]).isSuccess)

    let (tab, _) = tab()
    detachBodyFromChanges(tab)
    let diff = try tab.group.editor.openDiff(id("sub", .allChanges))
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

    let commitC = try commitInSub("sub", message: "C")
    pumpMain(
      until: {
        self.text(diff.newRevision) == EditorDiff.subproject(commitC)
          && diff.middleSource == EditorDiff.subproject(commitB) && diff.isCaughtUp
      }, "A → B → C は 2 ステップ連結")
    XCTAssertTrue(try engine(diff.newSurface).rows.hasRowBands)

    XCTAssertTrue(repo.git(["-C", "sub", "checkout", "-q", commitA]).isSuccess)
    pumpMain(
      until: { self.text(diff.newRevision) == EditorDiff.subproject(commitA) && diff.isCaughtUp },
      "A → B → A でもステージ済み変更が消えず 2 ステップ連結")
    XCTAssertEqual(diff.middleSource, EditorDiff.subproject(commitB))
    XCTAssertTrue(try engine(diff.newSurface).rows.hasRowBands)

    XCTAssertTrue(repo.git(["restore", "--staged", "sub"]).isSuccess)
    XCTAssertTrue(repo.git(["-C", "sub", "checkout", "-q", commitB]).isSuccess)
    pumpMain(
      until: {
        if case .twoWay? = diff.applied?.plan, diff.isCaughtUp { return true }
        return false
      }, "HEAD == index で非同期 2 層 .revisions へ遷移")
    XCTAssertNil(diff.middle, "2 層遷移後に middle がリーク残留しない")
  }

  func testAllChangesHandlesSubmoduleFileTypeSwaps() throws {
    try repo.addSubmodule("sub")
    let commitA = subHead("sub")
    let (tab, _) = tab()
    detachBodyFromChanges(tab)

    try FileManager.default.removeItem(at: repo.url("sub"))
    try repo.write("sub", "f1\nf2\n")
    let subToFile = try tab.group.editor.openDiff(id("sub", .allChanges))
    waitRows(subToFile, "サブモジュール→ファイル 2 層丸ごと置換") { self.removedLines($0) == [0] }
    XCTAssertNotNil(subToFile.document, "新しい側は編集可能な文書")
    XCTAssertEqual(subToFile.oldSource, .some(EditorDiff.subproject(commitA)))
    XCTAssertNil(subToFile.middle)

    XCTAssertTrue(repo.git(["add", "sub"]).isSuccess)
    try repo.write("sub", "f1\nF2\n")
    pumpMain(
      until: { subToFile.middleSource == "f1\nf2\n" && subToFile.isCaughtUp },
      "サブモジュール→ファイル置換のステージ後編集は 3 層 2 ステップ")
    XCTAssertTrue(try engine(subToFile.newSurface).rows.hasRowBands)

    try FileManager.default.removeItem(at: repo.url("sub"))
    try repo.write("sub/plain.txt", "plain\n")
    pumpMain(
      until: { subToFile.content == .unavailable(.directory) },
      "HEAD がサブモジュールでも index がテキストなら通常ディレクトリは表示不可")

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

    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    let c2 = try commitInSub("a.txt", message: "c2")
    pumpMain(
      until: {
        self.text(fileToSub.newRevision) == EditorDiff.subproject(c2)
          && fileToSub.middleSource == EditorDiff.subproject(c1) && fileToSub.isCaughtUp
      }, "ファイル→サブモジュール置換のステージ後コミットは 3 層 2 ステップ")
    XCTAssertTrue(try engine(fileToSub.newSurface).rows.hasRowBands)
  }

  func testAllChangesHandlesUnstagedSubmoduleFileTypeSwaps() throws {
    let (tab, _) = tab()
    detachBodyFromChanges(tab)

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
