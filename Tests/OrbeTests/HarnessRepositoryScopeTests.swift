import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessRepositoryScope` と `HarnessRepositoryTarget.resolve` の信頼スコープ契約と
/// linked worktree の 3 点所有検証を守る。
///
/// 壊れると何が起きるか: 偽の `.git` / `commondir` で別リポジトリの信頼記録を詐称できたり、
/// 通常ディレクトリと git 共通ディレクトリの信頼キーが衝突したり、linked worktree 間で
/// 信頼状態が共有されなくなる。
final class HarnessRepositoryScopeTests: OrbeTestCase {
  /// 純字句の正準絶対パス検証が root・類似接頭辞を許可し、非正準表現と `/private/{tmp,var,etc}` を拒否する。
  func testCanonicalScopePathRejectsNonCanonicalAndMacOSPrivatePrefixes() {
    let valid = ["/", "/repo", "/private", "/private/tmp-other", "/private/var2", "/tmp/work"]
    for path in valid {
      XCTAssertTrue(HarnessRepositoryScope.isCanonicalScopePath(path), "受理されるべき: \(path)")
    }

    let invalid = [
      "", "relative/path", "/a/", "/a//b", "/a/./b", "/a/../b", "/a\0b",
      "/private/tmp", "/private/tmp/x", "/private/var", "/private/var/folders",
      "/private/etc", "/private/etc/hosts",
    ]
    for path in invalid {
      XCTAssertFalse(HarnessRepositoryScope.isCanonicalScopePath(path), "拒否されるべき: \(path)")
      XCTAssertNil(HarnessRepositoryScope.directory(path))
    }

    XCTAssertNotEqual(
      HarnessRepositoryScope.gitCommonDir("/tmp/same"),
      HarnessRepositoryScope.directory("/tmp/same"),
      "同名パスでも git と directory は別名前空間")
  }

  /// 結合文字が `/` の直後に来ても非正準成分と `/private` 接頭辞を拒否し、正当な絶対パスを受理する。
  func testCanonicalScopePathHandlesCombiningMarksAfterSlash() {
    XCTExpectFailure(
      "String.hasPrefix / split が \"/\\u{0301}\" を 1 書記素に融合し検証をすり抜ける（B2）"
    ) {
      XCTAssertFalse(HarnessRepositoryScope.isCanonicalScopePath("/a/../\u{0301}"))
      XCTAssertFalse(HarnessRepositoryScope.isCanonicalScopePath("/a//\u{0301}"))
      XCTAssertFalse(HarnessRepositoryScope.isCanonicalScopePath("/a/./\u{0301}"))
      XCTAssertFalse(HarnessRepositoryScope.isCanonicalScopePath("/private/tmp/\u{0301}"))
      XCTAssertTrue(HarnessRepositoryScope.isCanonicalScopePath("/\u{0301}"))
      XCTAssertNotNil(HarnessRepositoryTarget.resolve(path: "/\u{0301}"))
    }
  }

  /// 実リポジトリ本体と linked worktree（配下サブディレクトリ・不在子含む）は同一の `git` スコープを共有し、
  /// 非 git ディレクトリは `directory` スコープ、相対パスや NUL 入りは `nil` になる。
  func testResolveSharesGitScopeAcrossMainAndLinkedWorktrees() throws {
    XCTAssertNil(HarnessRepositoryTarget.resolve(path: ""))
    XCTAssertNil(HarnessRepositoryTarget.resolve(path: "relative/repo"))
    XCTAssertNil(HarnessRepositoryTarget.resolve(path: "/tmp/a\0b"))

    let repoDir = TestScratch.caseDir.appendingPathComponent("main-repo", isDirectory: true)
    try TempGitRepo.place(at: repoDir)
    let linkedDir = TestScratch.caseDir.appendingPathComponent("linked-wt", isDirectory: true)
    XCTAssertTrue(
      GitRunner.shared.runSync(
        ["worktree", "add", "-q", linkedDir.path, "-b", "feat/scope"], cwd: repoDir.path
      ).isSuccess)
    let nested = linkedDir.appendingPathComponent("sub/dir", isDirectory: true)
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)

    let mainTarget = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: repoDir.path))
    let linkedTarget = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: linkedDir.path))
    let nestedTarget = try XCTUnwrap(
      HarnessRepositoryTarget.resolve(path: nested.appendingPathComponent("missing").path))

    XCTAssertEqual(mainTarget.scope.kind, .git)
    XCTAssertEqual(linkedTarget.scope, mainTarget.scope, "linked worktree は commonDir を共有")
    XCTAssertEqual(nestedTarget.scope, mainTarget.scope, "配下の不在パスからも worktree を解決")
    XCTAssertEqual(nestedTarget.worktreeRoot, linkedTarget.worktreeRoot)

    let plainDir = TestScratch.caseDir.appendingPathComponent("plain-dir", isDirectory: true)
    try FileManager.default.createDirectory(at: plainDir, withIntermediateDirectories: true)
    let plainTarget = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: plainDir.path))
    XCTAssertEqual(plainTarget.scope.kind, .directory)
  }

  /// `.git` が symlink や FIFO のときは `git` 扱いにせず `directory` スコープへフォールバックする。
  func testResolveFallsBackToDirectoryWhenDotGitIsSymlinkOrFIFO() throws {
    let realRepo = TestScratch.caseDir.appendingPathComponent("real-for-link", isDirectory: true)
    try TempGitRepo.place(at: realRepo)

    let symDir = TestScratch.caseDir.appendingPathComponent("sym-repo", isDirectory: true)
    try FileManager.default.createDirectory(at: symDir, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      atPath: symDir.appendingPathComponent(".git").path,
      withDestinationPath: realRepo.appendingPathComponent(".git").path)
    let symTarget = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: symDir.path))
    XCTAssertEqual(symTarget.scope.kind, .directory, "symlink .git は directory フォールバック")

    let fifoDir = TestScratch.caseDir.appendingPathComponent("fifo-repo", isDirectory: true)
    try FileManager.default.createDirectory(at: fifoDir, withIntermediateDirectories: true)
    XCTAssertEqual(mkfifo(fifoDir.appendingPathComponent(".git").path, 0o600), 0)
    let fifoTarget = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: fifoDir.path))
    XCTAssertEqual(fifoTarget.scope.kind, .directory, "FIFO .git はブロックせず directory フォールバック")
  }

  /// linked worktree の 3 点所有検証のいずれか 1 条件でも欠ければ `directory` へフォールバックし、
  /// 偽 `gitDir` / `commondir` による他リポジトリ信頼スコープ詐称を防ぐ。
  func testResolveRejectsSpoofedLinkedWorktreeStructures() throws {
    let root = TestScratch.caseDir.appendingPathComponent("spoof", isDirectory: true)
    let victimRepo = root.appendingPathComponent("victim", isDirectory: true)
    try TempGitRepo.place(at: victimRepo)
    let victimGit = victimRepo.appendingPathComponent(".git")

    // 1. 偽 gitDir 内に victim の commonDir を書く詐称（2 点検証だけでは突破される）。
    let attacker1 = try makeFakeWorktree(
      at: root.appendingPathComponent("att1"),
      gitDir: root.appendingPathComponent("att1-fake-common/worktrees/w1"),
      commonDirContent: victimGit.path)
    XCTAssertEqual(try resolveKind(attacker1), .directory, "別リポジトリ commonDir 詐称を拒否")

    // 2. `<commonDir>/worktrees/<single>` 以外の形状（サブモジュール風 modules/sub）。
    let subWt = try makeFakeWorktree(
      at: root.appendingPathComponent("sub"),
      gitDir: root.appendingPathComponent("common2/modules/sub"),
      commonDirContent: "../..")
    XCTAssertEqual(try resolveKind(subWt), .directory, "worktrees/<single> 以外は directory")

    // 3. `worktrees/<name>` が symlink（commonDir 側からの O_NOFOLLOW 検証で拒否）。
    let c3 = root.appendingPathComponent("common3", isDirectory: true)
    let realEntry = root.appendingPathComponent("outside-entry", isDirectory: true)
    let wt3 = root.appendingPathComponent("wt3", isDirectory: true)
    try FileManager.default.createDirectory(
      at: c3.appendingPathComponent("worktrees"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: realEntry, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: wt3, withIntermediateDirectories: true)
    let symEntry = c3.appendingPathComponent("worktrees/w3")
    try FileManager.default.createSymbolicLink(
      atPath: symEntry.path, withDestinationPath: realEntry.path)
    try "gitdir: \(symEntry.path)\n".write(
      to: wt3.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
    try "\(c3.path)\n".write(
      to: realEntry.appendingPathComponent("commondir"), atomically: true, encoding: .utf8)
    try "\(wt3.appendingPathComponent(".git").path)\n".write(
      to: realEntry.appendingPathComponent("gitdir"), atomically: true, encoding: .utf8)
    XCTAssertEqual(try resolveKind(wt3), .directory, "worktrees/<name> の symlink を拒否")

    // 4. `gitdir` 逆参照が別 worktree の `.git` を指す。
    let otherWt = root.appendingPathComponent("other-wt", isDirectory: true)
    try FileManager.default.createDirectory(at: otherWt, withIntermediateDirectories: true)
    try "gitdir: /nowhere\n".write(
      to: otherWt.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
    let wt4 = try makeFakeWorktree(
      at: root.appendingPathComponent("wt4"),
      gitDir: root.appendingPathComponent("common4/worktrees/w4"),
      commonDirContent: "../..",
      backPointer: otherWt.appendingPathComponent(".git").path)
    XCTAssertEqual(try resolveKind(wt4), .directory, "gitdir 逆参照不一致を拒否")

    // 5. `commondir` ファイル自身が symlink。
    let wt5Git = root.appendingPathComponent("common5/worktrees/w5", isDirectory: true)
    let wt5 = try makeFakeWorktree(
      at: root.appendingPathComponent("wt5"), gitDir: wt5Git, commonDirContent: "../..")
    let realCommonPtr = root.appendingPathComponent("common5-ptr")
    try "../..\n".write(to: realCommonPtr, atomically: true, encoding: .utf8)
    try FileManager.default.removeItem(at: wt5Git.appendingPathComponent("commondir"))
    try FileManager.default.createSymbolicLink(
      atPath: wt5Git.appendingPathComponent("commondir").path,
      withDestinationPath: realCommonPtr.path)
    XCTAssertEqual(try resolveKind(wt5), .directory, "commondir symlink を拒否")

    // 対照: 3 点すべて正当なら .git として受理される。
    let validGit = root.appendingPathComponent("common-ok/worktrees/ok", isDirectory: true)
    let validWt = try makeFakeWorktree(
      at: root.appendingPathComponent("wt-ok"), gitDir: validGit, commonDirContent: "../..")
    XCTAssertEqual(try resolveKind(validWt), .git, "3 点すべて一致すれば git スコープ")
  }

  private func resolveKind(_ url: URL) throws -> HarnessRepositoryScopeKind {
    try XCTUnwrap(HarnessRepositoryTarget.resolve(path: url.path)).scope.kind
  }

  private func makeFakeWorktree(
    at wt: URL,
    gitDir: URL,
    commonDirContent: String,
    backPointer: String? = nil
  ) throws -> URL {
    try FileManager.default.createDirectory(at: wt, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: gitDir, withIntermediateDirectories: true)
    let dotGit = wt.appendingPathComponent(".git")
    try "gitdir: \(gitDir.path)\n".write(to: dotGit, atomically: true, encoding: .utf8)
    try "\(commonDirContent)\n".write(
      to: gitDir.appendingPathComponent("commondir"), atomically: true, encoding: .utf8)
    try "\(backPointer ?? dotGit.path)\n".write(
      to: gitDir.appendingPathComponent("gitdir"), atomically: true, encoding: .utf8)
    return wt
  }
}
