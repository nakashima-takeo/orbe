import OrbeTestSupport
import XCTest

@testable import Orbe

final class GitWorktreeRootTests: OrbeTestCase {
  private var dir: URL!

  override func setUpWithError() throws {
    dir = TestScratch.caseDir
      .appendingPathComponent("orbe-wtroot-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  }

  private func canonical(_ rel: String) -> String {
    GitWorktreeRoot.normalizedPath(dir.appendingPathComponent(rel).path)
  }

  private func mkdir(_ rel: String) throws {
    try FileManager.default.createDirectory(
      at: dir.appendingPathComponent(rel), withIntermediateDirectories: true)
  }

  private func touch(_ rel: String, _ body: String = "") throws {
    try body.write(to: dir.appendingPathComponent(rel), atomically: true, encoding: .utf8)
  }

  func testLocateFindsNearestAncestorHoldingGitDirectory() throws {
    try mkdir("repo/.git")
    try mkdir("repo/src/deep")

    XCTAssertEqual(
      GitWorktreeRoot.locate(cwd: canonical("repo/src/deep")), canonical("repo"), "子から上へ辿る")
    XCTAssertEqual(GitWorktreeRoot.locate(cwd: canonical("repo")), canonical("repo"), "ルート自身も自分を返す")
  }

  func testLocateAcceptsGitFileOfLinkedWorktree() throws {
    try mkdir("repo/.git")
    try mkdir("repo/wt/pkg")
    try touch("repo/wt/.git", "gitdir: /elsewhere/.git/worktrees/wt\n")

    XCTAssertEqual(
      GitWorktreeRoot.locate(cwd: canonical("repo/wt/pkg")), canonical("repo/wt"), "近い .git file")
  }

  func testLocateReturnsNilOutsideGit() throws {
    try mkdir("plain/sub")

    XCTAssertNil(GitWorktreeRoot.locate(cwd: canonical("plain/sub")))
  }

  func testRootOfAPathOutsideGitIsThePathItself() throws {
    try mkdir("plain/sub")
    try FileManager.default.createSymbolicLink(
      at: dir.appendingPathComponent("link"),
      withDestinationURL: dir.appendingPathComponent("plain"))

    XCTAssertEqual(
      GitWorktreeRoot.root(of: dir.appendingPathComponent("link/sub").path), canonical("plain/sub"),
      "symlink 越しでも正準形")
  }

  func testLocateReturnsCanonicalRootEvenWhenCwdIsMissingBehindSymlink() throws {
    try mkdir("repo/.git")
    try FileManager.default.createSymbolicLink(
      at: dir.appendingPathComponent("link"), withDestinationURL: dir.appendingPathComponent("repo")
    )

    XCTAssertEqual(
      GitWorktreeRoot.locate(cwd: dir.appendingPathComponent("link/gone").path), canonical("repo"),
      "不在の cwd を symlink 越しに渡してもルートは正準形")
  }

  func testBranchIsTheHeadOfTheRootIncludingALinkedWorktree() throws {
    let repo = canonical("repo")
    let linked = canonical("wt")
    let git = { (args: [String], cwd: String) in
      XCTAssertTrue(GitRunner.shared.runSync(args, cwd: cwd).isSuccess, args.joined(separator: " "))
    }
    try mkdir("repo")
    git(["init", "-q", "-b", "main"], repo)
    git(
      [
        "-c", "user.email=t@example.com", "-c", "user.name=t", "commit", "-q", "--allow-empty",
        "-m", "init",
      ], repo)
    git(["worktree", "add", "-q", "-b", "feat/x", linked], repo)

    XCTAssertEqual(GitWorktreeRoot.branch(at: repo), "main")
    XCTAssertEqual(GitWorktreeRoot.branch(at: linked), "feat/x")

    git(["checkout", "-q", "--detach"], linked)
    XCTAssertNil(GitWorktreeRoot.branch(at: linked), "detached")
    try mkdir("plain")
    XCTAssertNil(GitWorktreeRoot.branch(at: canonical("plain")), "git の外")
  }

  func testBranchIsUnknownInAReftableRepository() throws {
    let repo = canonical("repo")
    try mkdir("repo")
    XCTAssertTrue(
      GitRunner.shared.runSync(["init", "-q", "-b", "main", "--ref-format=reftable"], cwd: repo)
        .isSuccess)
    XCTAssertTrue(
      try String(contentsOfFile: "\(repo)/.git/HEAD", encoding: .utf8).contains(".invalid"),
      "前提: HEAD は置き物")

    XCTAssertNil(GitWorktreeRoot.branch(at: repo))
  }

  func testNormalizedPathResolvesSymlinksAndRelativeComponents() throws {
    try mkdir("repo/.git")
    try mkdir("repo/src")
    try FileManager.default.createSymbolicLink(
      at: dir.appendingPathComponent("link"), withDestinationURL: dir.appendingPathComponent("repo")
    )

    XCTAssertEqual(
      GitWorktreeRoot.normalizedPath(dir.appendingPathComponent("link/src/../src").path),
      canonical("repo/src"), "symlink と .. を解く")
    XCTAssertEqual(
      GitWorktreeRoot.locate(cwd: dir.appendingPathComponent("link/src").path), canonical("repo"),
      "symlink 越しでもルートは正準形")
    XCTAssertEqual(
      GitWorktreeRoot.normalizedPath("/private/tmp"), GitWorktreeRoot.normalizedPath("/tmp"),
      "macOS の /tmp と /private/tmp は同じ正準形")
  }

  func testWorktreeIdentityResolvesAliasesAndRejectsInvalidPaths() throws {
    try mkdir("real")
    try FileManager.default.createSymbolicLink(
      at: dir.appendingPathComponent("link"), withDestinationURL: dir.appendingPathComponent("real")
    )
    let missing = dir.path + "/link/./sub/../gone//topic"
    let actual = dir.path + "/real/gone/topic"
    XCTAssertTrue(GitWorktreeRoot.sameWorktreePath(missing, actual))
    XCTAssertFalse(GitWorktreeRoot.sameWorktreePath(missing, actual + "-other"))
    try touch("real/a")
    let first = dir.path + "/real/a"
    let second = dir.path + "/real/b"
    try FileManager.default.linkItem(atPath: first, toPath: second)
    XCTAssertTrue(GitWorktreeRoot.sameWorktreePath(first, second))
    for invalid in ["", first + "\0ignored"] {
      XCTAssertFalse(GitWorktreeRoot.sameWorktreePath(invalid, invalid))
      XCTAssertFalse(GitWorktreeRoot.sameWorktreePath(invalid, first))
      XCTAssertFalse(GitWorktreeRoot.sameWorktreePath(first, invalid))
    }
  }

  func testMissingWorktreeNamesFollowVolumeCaseSensitivityAndUnicodeNormalization() throws {
    let volume = try dir.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
    let sensitive = try XCTUnwrap(volume.volumeSupportsCaseSensitiveNames)
    let path = dir.path + "/missing/Caf\u{00E9}"
    let decomposed = dir.path + "/missing/Cafe\u{0301}"
    let lowercase = dir.path + "/missing/caf\u{00E9}"
    XCTAssertTrue(GitWorktreeRoot.sameWorktreePath(path, decomposed))
    XCTAssertEqual(GitWorktreeRoot.sameWorktreePath(decomposed, lowercase), !sensitive)
    if !sensitive {
      let key = GitWorktreeRoot.worktreePathKey(for: decomposed)
      XCTAssertTrue(key.utf8.suffix("café".utf8.count).elementsEqual("café".utf8))
    }
  }

  func testNormalizedPathOfAMissingPathIsLinear() throws {
    try mkdir("real")
    try FileManager.default.createSymbolicLink(
      at: dir.appendingPathComponent("link"), withDestinationURL: dir.appendingPathComponent("real")
    )
    let missing = String(repeating: "/a", count: 10_000)
    let began = Date()
    let found = GitWorktreeRoot.normalizedPath(
      evenIfMissing: dir.appendingPathComponent("link").path + missing)
    XCTAssertLessThan(Date().timeIntervalSince(began), 0.5)
    XCTAssertTrue(found == canonical("real") + missing, "実体のパスに末尾を足したもの: \(found.prefix(200))")
  }

  func testWorktreeRelativePathValidationRejectsInvalidAndDotGitComponents() {
    let rejected = [
      "",
      "\0",
      "a.txt\0",
      "a.txt\0extra",
      "a/b\0c",
      "/",
      "/a.txt",
      "a.txt/",
      "a//b.txt",
      ".",
      "./a.txt",
      "a/./b.txt",
      "a/.",
      "..",
      "../a.txt",
      "a/../b.txt",
      "a/..",
      ".git",
      ".GIT",
      ".Git",
      ".git/config",
      ".GIT/config",
      "a/.Git/b",
      "sub/.git",
      ".git/\u{0301}a",
      "\u{0600}/.git",
      "a\u{0600}/.git",
      "../\u{0301}a",
      "\u{0600}/..",
    ]
    for path in rejected {
      XCTAssertNil(
        GitWorktreeRoot.splitValidWorktreeRelativePath(path),
        "不正な相対パスは分割を拒否する: \(path.debugDescription)")
      XCTAssertFalse(
        GitWorktreeRoot.isValidWorktreeRelativePath(path),
        "不正な相対パスは false を返す: \(path.debugDescription)")
    }
  }

  func testWorktreeRelativePathValidationAcceptsValidPathsAndSplitsComponents() {
    let accepted: [(path: String, components: [String])] = [
      ("a.txt", ["a.txt"]),
      (".gitignore", [".gitignore"]),
      (".github/workflows/ci.yml", [".github", "workflows", "ci.yml"]),
      ("a.git", ["a.git"]),
      ("dir/.gitkeep", ["dir", ".gitkeep"]),
      ("\u{0301}a", ["\u{0301}a"]),
      ("\u{0301}sub/a.txt", ["\u{0301}sub", "a.txt"]),
      ("\u{0600}/a.txt", ["\u{0600}", "a.txt"]),
      ("a\u{0600}/b.txt", ["a\u{0600}", "b.txt"]),
    ]
    for entry in accepted {
      XCTAssertEqual(
        GitWorktreeRoot.splitValidWorktreeRelativePath(entry.path), entry.components,
        "正当な相対パスは UTF-8 スラッシュ区切りで成分を返す: \(entry.path.debugDescription)")
      XCTAssertTrue(
        GitWorktreeRoot.isValidWorktreeRelativePath(entry.path),
        "正当な相対パスは true を返す: \(entry.path.debugDescription)")
    }
  }

  func testWorktreeRelativePathPreservesLeadingBOMInComponents() {
    for components in [["\u{FEFF}a.txt"], ["dir", "\u{FEFF}b.txt"], ["\u{FEFF}.git"]] {
      let path = components.joined(separator: "/")
      XCTAssertEqual(GitWorktreeRoot.splitValidWorktreeRelativePath(path), components)
    }
  }
}
