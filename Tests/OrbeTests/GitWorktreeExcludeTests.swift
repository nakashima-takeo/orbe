import OrbeTestSupport
import XCTest

@testable import Orbe

final class GitWorktreeExcludeTests: OrbeTestCase {

  func testOutsideWorkingTreeReturnsNil() {
    XCTAssertNil(
      GitWorktreeExclude.entry(
        worktreePath: "/g/orbe-worktrees/feat-x", worktreeRoot: "/g/orbe", parentIsNew: true))
    XCTAssertNil(
      GitWorktreeExclude.entry(
        worktreePath: "/g/orbe-feat-x", worktreeRoot: "/g/orbe", parentIsNew: true),
      "接頭辞が一致するだけの兄弟ディレクトリは中ではない")
  }

  func testInsideUsesParentDirectoryWhenParentIsNew() {
    let entry = GitWorktreeExclude.entry(
      worktreePath: "/g/orbe/.worktrees/feat-x", worktreeRoot: "/g/orbe", parentIsNew: true)
    XCTAssertEqual(entry?.relativePath, ".worktrees")
    XCTAssertEqual(entry?.pattern, "/.worktrees/", "root 起点アンカー・ディレクトリ限定")
    XCTAssertEqual(entry?.checkPath, ".worktrees/", "check-ignore にはディレクトリとして問う")
  }

  func testDirectChildUsesItself() {
    let entry = GitWorktreeExclude.entry(
      worktreePath: "/g/orbe/feat-x", worktreeRoot: "/g/orbe", parentIsNew: true)
    XCTAssertEqual(entry?.pattern, "/feat-x/", "root 全体を除外しない")
  }

  func testNormalizesBeforeComparing() {
    XCTAssertEqual(
      GitWorktreeExclude.entry(
        worktreePath: "/g/orbe/./.worktrees/feat-x", worktreeRoot: "/g/orbe/", parentIsNew: true
      )?.pattern, "/.worktrees/")
    XCTAssertNil(
      GitWorktreeExclude.entry(
        worktreePath: "/g/orbe/../other/wt", worktreeRoot: "/g/orbe", parentIsNew: true))
  }

  func testPathWithNewlineReturnsNil() {
    XCTAssertNil(
      GitWorktreeExclude.entry(
        worktreePath: "/g/orbe/a\nb/feat-x", worktreeRoot: "/g/orbe", parentIsNew: true))
  }

  func testCombiningSlashAndNewlinesDoNotBypassBoundaries() {
    let extend = GitWorktreeExclude.entry(
      worktreePath: "/g/orbe/\u{0301}wt/feat-x", worktreeRoot: "/g/orbe", parentIsNew: true)
    XCTAssertEqual(extend?.relativePath, "\u{0301}wt")
    XCTAssertEqual(extend?.pattern, "/\u{0301}wt/")

    let prependChild = GitWorktreeExclude.entry(
      worktreePath: "/g/orbe/wt\u{0600}/feat-x", worktreeRoot: "/g/orbe", parentIsNew: true)
    XCTAssertEqual(prependChild?.relativePath, "wt\u{0600}")
    XCTAssertEqual(prependChild?.pattern, "/wt\u{0600}/")

    let prependRoot = GitWorktreeExclude.entry(
      worktreePath: "/g/orbe\u{0600}/wt/feat-x", worktreeRoot: "/g/orbe\u{0600}", parentIsNew: true)
    XCTAssertEqual(prependRoot?.relativePath, "wt")
    XCTAssertEqual(prependRoot?.pattern, "/wt/")

    XCTAssertNil(
      GitWorktreeExclude.entry(
        worktreePath: "/g/orbe\u{0600}/wt/feat-x", worktreeRoot: "/g/orbe", parentIsNew: true))
    XCTAssertNil(
      GitWorktreeExclude.entry(
        worktreePath: "/g/orbe\u{0301}/wt/feat-x", worktreeRoot: "/g/orbe", parentIsNew: true))

    for badPath in [
      "/g/orbe/a\r\nb/feat-x",
      "/g/orbe/a\r\u{0301}b/feat-x",
      "/g/orbe/a\n\u{0301}b/feat-x",
      "/g/orbe/a\r\n\u{0308}b/feat-x",
    ] {
      XCTAssertNil(
        GitWorktreeExclude.entry(worktreePath: badPath, worktreeRoot: "/g/orbe", parentIsNew: true),
        badPath)
    }
  }

  func testMatchesCanonicallyEquivalentNFCAndNFDPaths() {
    let nfdRootVsNFCPath = GitWorktreeExclude.entry(
      worktreePath: "/g/プロジェクト/.worktrees/feat-x",
      worktreeRoot: "/g/フ\u{309A}ロシ\u{3099}ェクト",
      parentIsNew: true)
    XCTAssertEqual(nfdRootVsNFCPath?.relativePath, ".worktrees")
    XCTAssertEqual(nfdRootVsNFCPath?.pattern, "/.worktrees/")

    let nfcRootVsNFDPath = GitWorktreeExclude.entry(
      worktreePath: "/g/か\u{3099}/フ\u{309A}ロシ\u{3099}ェクト/.worktrees/feat-x",
      worktreeRoot: "/g/が/プロジェクト",
      parentIsNew: true)
    XCTAssertEqual(nfcRootVsNFDPath?.relativePath, ".worktrees")

    let nfdRootVsCombiningSlashPath = GitWorktreeExclude.entry(
      worktreePath: "/g/が/\u{0301}wt/feat-x",
      worktreeRoot: "/g/か\u{3099}",
      parentIsNew: true)
    XCTAssertEqual(nfdRootVsCombiningSlashPath?.relativePath, "\u{0301}wt")
  }

  func testRejectsRootEmptyAndRelativeWorktreeRoot() {
    XCTAssertNil(
      GitWorktreeExclude.entry(
        worktreePath: "/g/orbe/wt/feat-x", worktreeRoot: "/", parentIsNew: true))
    XCTAssertNil(
      GitWorktreeExclude.entry(
        worktreePath: "/g/orbe/wt/feat-x", worktreeRoot: "", parentIsNew: true))
    XCTAssertNil(
      GitWorktreeExclude.entry(
        worktreePath: "/g/orbe/wt/feat-x", worktreeRoot: "g/orbe", parentIsNew: true))
  }

  private func makeCommonDir() throws -> URL {
    let dir = TestScratch.caseDir
      .appendingPathComponent("orbe-exclude-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  func testAppendKeepsExistingContent() throws {
    let commonDir = try makeCommonDir()
    let infoDir = commonDir.appendingPathComponent("info")
    try FileManager.default.createDirectory(at: infoDir, withIntermediateDirectories: true)
    let file = infoDir.appendingPathComponent("exclude")
    try "# existing\n/tmp-dir/".write(to: file, atomically: true, encoding: .utf8)

    GitWorktreeExclude.append(
      GitWorktreeExclude.Entry(relativePath: ".worktrees"), toCommonDir: commonDir.path)
    let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
    XCTAssertEqual(lines.first, "# existing")
    XCTAssertTrue(lines.contains("/tmp-dir/"))
    XCTAssertTrue(lines.contains("/.worktrees/"))
  }

  func testAppendPreservesNonUTF8ExistingContent() throws {
    let commonDir = try makeCommonDir()
    let infoDir = commonDir.appendingPathComponent("info")
    try FileManager.default.createDirectory(at: infoDir, withIntermediateDirectories: true)
    let file = infoDir.appendingPathComponent("exclude")
    let original = Data([0x23, 0x20, 0x8D, 0xEC, 0x8B, 0xC6, 0x0A]) + Data("/secret/\n".utf8)
    try original.write(to: file)
    XCTAssertNil(try? String(contentsOf: file, encoding: .utf8), "前提: UTF-8 では読めない")

    XCTAssertTrue(
      GitWorktreeExclude.append(
        GitWorktreeExclude.Entry(relativePath: ".worktrees"), toCommonDir: commonDir.path))
    let after = try Data(contentsOf: file)
    XCTAssertTrue(after.starts(with: original), "既存バイト列をそのまま残す")
    XCTAssertNotNil(after.range(of: Data("/.worktrees/\n".utf8)), "そのうえで追記する")
  }
}

@MainActor
final class GitWorktreeExcludeIntegrationTests: OrbeTestCase {
  private var dir: URL!
  private var repo: GitRepo!

  override func setUpWithError() throws {
    dir = TestScratch.caseDir
      .appendingPathComponent("orbe-exclude-repo-\(UUID().uuidString)")
    try TempGitRepo.place(at: dir)
    repo = try open()
  }

  @discardableResult
  private func git(_ args: [String]) -> GitRunner.Output {
    GitRunner.shared.runSync(args, cwd: dir.path)
  }

  private func open() throws -> GitRepo {
    var opened: GitRepo?
    let done = expectation(description: "GitRepo.open")
    GitRepo.open(cwd: dir.path) {
      opened = $0.repo
      done.fulfill()
    }
    wait(for: [done], timeout: 10)
    return try XCTUnwrap(opened)
  }

  private func createWorktree(at path: String, branch: String) {
    let entry = GitWorktreeExclude.entry(
      worktreePath: path, worktreeRoot: repo.root,
      parentIsNew: !FileManager.default.fileExists(
        atPath: (path as NSString).deletingLastPathComponent))
    guard git(["worktree", "add", "-q", path, "-b", branch]).isSuccess else { return }
    let done = expectation(description: "exclude")
    repo.applyWorktreeExclude(entry, worktreeRoot: repo.root) { done.fulfill() }
    wait(for: [done], timeout: 10)
  }

  private func excludeFileText() -> String {
    let file = (repo.commonDir as NSString).appendingPathComponent("info/exclude")
    return (try? String(contentsOfFile: file, encoding: .utf8)) ?? ""
  }

  private func occurrences(of pattern: String) -> Int {
    excludeFileText().split(separator: "\n", omittingEmptySubsequences: false)
      .filter { $0.trimmingCharacters(in: .whitespaces) == pattern }.count
  }

  func testInsideRepoExcludesAndKeepsStatusClean() throws {
    createWorktree(
      at: (repo.root as NSString).appendingPathComponent(".worktrees/feat-x"), branch: "feat-x")
    XCTAssertEqual(occurrences(of: "/.worktrees/"), 1)
    XCTAssertEqual(git(["status", "--porcelain"]).stdoutText, "", "除外済みなので untracked が出ない")

    createWorktree(
      at: (repo.root as NSString).appendingPathComponent(".worktrees/feat-y"), branch: "feat-y")
    XCTAssertEqual(occurrences(of: "/.worktrees/"), 1, "二度目でエントリが重複しない")
    XCTAssertEqual(git(["status", "--porcelain"]).stdoutText, "")
  }

  func testAlreadyIgnoredIsLeftToUser() throws {
    try ".worktrees/\n".write(
      toFile: (repo.root as NSString).appendingPathComponent(".gitignore"), atomically: true,
      encoding: .utf8)
    createWorktree(
      at: (repo.root as NSString).appendingPathComponent(".worktrees/feat-x"), branch: "feat-x")
    XCTAssertEqual(occurrences(of: "/.worktrees/"), 0, "ユーザーが既に塞いでいるなら足さない")
  }

  func testFailedCreationLeavesExcludeUntouched() throws {
    let docs = (repo.root as NSString).appendingPathComponent("docs")
    try FileManager.default.createDirectory(atPath: docs, withIntermediateDirectories: true)
    try "d".write(
      toFile: (docs as NSString).appendingPathComponent("readme.md"), atomically: true,
      encoding: .utf8)
    XCTAssertTrue(git(["add", "-A"]).isSuccess)
    XCTAssertTrue(git(["commit", "-qm", "docs"]).isSuccess)
    let before = excludeFileText()
    let model = WorktreePaletteModel()
    let provider = WorktreePaletteDataProvider(
      cwd: repo.root, model: model, localization: LocalizationStore(language: .ja),
      worktreeTemplate: "{repo_path}/{slug}", openLists: .idle())
    provider.load()
    XCTAssertTrue(waitUntil(20) { provider.facts.repo != nil }, "前提: リポジトリを解決できている")

    var outcome: WorktreeRepoFacts.PrepareOutcome?
    provider.facts.prepareDirectory(for: .newBranch(name: "docs", base: .defaultBranch)) {
      outcome = $0
    }
    XCTAssertTrue(waitUntil(20) { outcome != nil }, "解決が返らない")

    guard case .resolved(.failed) = try XCTUnwrap(outcome) else {
      return XCTFail("前提: 作成は失敗する: \(String(describing: outcome))")
    }
    XCTAssertEqual(excludeFileText(), before, "失敗した作成の除外を残さない")
    XCTAssertEqual(occurrences(of: "/docs/"), 0, "ユーザーの docs/ を隠さない")
    withExtendedLifetime(model) {}
  }

  func testExistingParentExcludesOnlyTheWorktreeItself() throws {
    let src = (repo.root as NSString).appendingPathComponent("src")
    try FileManager.default.createDirectory(atPath: src, withIntermediateDirectories: true)
    try "s".write(
      toFile: (src as NSString).appendingPathComponent("main.swift"), atomically: true,
      encoding: .utf8)
    XCTAssertTrue(git(["add", "-A"]).isSuccess)
    XCTAssertTrue(git(["commit", "-qm", "src"]).isSuccess)

    createWorktree(at: (src as NSString).appendingPathComponent("feat-x"), branch: "feat-x")
    XCTAssertEqual(occurrences(of: "/src/feat-x/"), 1)
    XCTAssertEqual(occurrences(of: "/src/"), 0, "src を丸ごと除外しない")

    try "new".write(
      toFile: (src as NSString).appendingPathComponent("added.swift"), atomically: true,
      encoding: .utf8)
    XCTAssertTrue(
      git(["status", "--porcelain"]).stdoutText.contains("src/added.swift"),
      "src 配下の新規ファイルは今も見える")
  }
}
