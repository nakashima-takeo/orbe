import XCTest

@testable import Orbe

/// 実 git 層: `gitDir` の解決と観測（status・index の OID・blob）。壊れると linked worktree で index の変化を
/// 監視できない、status がユーザー設定で変わる、baseline が別の版になる。
final class GitRepoObserveTests: OrbeTestCase {
  private var repo: TempGitRepo!

  override func setUpWithError() throws {
    repo = try TempGitRepo()
  }

  /// 本体では `<root>/.git`、linked worktree では `<commonDir>/worktrees/<name>`。綴りは git のまま。
  func testGitDirResolvesForMainAndLinkedWorktrees() throws {
    let main = try repo.open()
    XCTAssertEqual(
      GitWorktreeRoot.normalizedPath(main.gitDir), repo.root + "/.git")
    XCTAssertEqual(GitWorktreeRoot.normalizedPath(main.commonDir), repo.root + "/.git")

    let linkedRoot = repo.addWorktree("wt", branch: "feat/wt")
    var linked: GitRepo?
    let done = expectation(description: "open linked")
    GitRepo.open(cwd: linkedRoot) {
      linked = $0
      done.fulfill()
    }
    wait(for: [done], timeout: 20)
    let opened = try XCTUnwrap(linked)
    XCTAssertEqual(GitWorktreeRoot.normalizedPath(opened.root), linkedRoot)
    XCTAssertEqual(GitWorktreeRoot.normalizedPath(opened.gitDir), repo.root + "/.git/worktrees/wt")
    XCTAssertEqual(GitWorktreeRoot.normalizedPath(opened.commonDir), repo.root + "/.git")
  }

  /// status は M / A / 未追跡を相対パスで返す。未追跡は新しいフォルダの中もファイル 1 件ずつで、ディレクトリの形で
  /// 出るのは未追跡の入れ子のリポジトリだけ（前方一致で引ける）。ユーザーの `status.showUntrackedFiles=no` が
  /// あっても未追跡は出る。
  func testStatusReflectsTheWorktreeRegardlessOfUserSettings() throws {
    let git = try repo.open()
    XCTAssertTrue(repo.git(["config", "status.showUntrackedFiles", "no"]).isSuccess)
    try repo.write("a.txt", "changed\n")
    try repo.write("b.txt", "new\n")
    XCTAssertTrue(repo.git(["add", "b.txt"]).isSuccess)
    try repo.write("notes.txt", "n\n")
    try repo.write("dir/inner.txt", "i\n")
    try repo.write("dir/deeper/x.txt", "x\n")
    try FileManager.default.createDirectory(
      atPath: repo.root + "/nested", withIntermediateDirectories: true)
    XCTAssertTrue(repo.git(["init", "-q"], in: repo.root + "/nested").isSuccess)
    try repo.write("nested/n.txt", "n\n")

    let status = try XCTUnwrap(self.status(git))
    XCTAssertEqual(status.badge(of: "a.txt"), .modified)
    XCTAssertEqual(status.badge(of: "b.txt"), .added)
    XCTAssertEqual(status.badge(of: "notes.txt"), .untracked)
    XCTAssertEqual(status.entries["dir/inner.txt"]?.unstaged, .untracked, "フォルダの中も 1 件ずつ")
    XCTAssertEqual(status.entries["dir/deeper/x.txt"]?.unstaged, .untracked)
    XCTAssertEqual(status.untrackedDirectories, ["nested"], "入れ子のリポジトリだけがディレクトリの形")
    XCTAssertEqual(status.badge(of: "nested/n.txt"), .untracked)
  }

  /// index から外して作業ツリーに残したファイル（`git rm --cached`）は、ステージ済みの削除と未追跡の両方を持つ。
  func testAFileRemovedOnlyFromTheIndexIsBothAStagedDeletionAndUntracked() throws {
    let git = try repo.open()
    XCTAssertTrue(repo.git(["rm", "-q", "--cached", "a.txt"]).isSuccess)

    let status = try XCTUnwrap(self.status(git))
    XCTAssertEqual(
      status.entries["a.txt"], GitStatus.Entry(staged: .deleted, unstaged: .untracked))
    XCTAssertEqual(status.badge(of: "a.txt"), .untracked, "ツリーの印は未追跡のまま")
  }

  /// 前の値と比べて読む——同じなら「同じ」、違えば新しい値、git が失敗すれば「失敗」（前の値を変えさせない）。
  func testStatusIsComparedWithThePreviousValue() throws {
    let git = try repo.open()
    let first = try XCTUnwrap(status(git))
    XCTAssertEqual(read(git, comparedTo: first), .unchanged)

    try repo.write("b.txt", "new\n")
    guard case .changed(let second) = read(git, comparedTo: first) else {
      return XCTFail("未追跡が増えたら変わる")
    }
    XCTAssertEqual(second.entries["b.txt"]?.unstaged, .untracked)

    try FileManager.default.removeItem(atPath: repo.root + "/.git/HEAD")
    XCTAssertEqual(read(git, comparedTo: second), .failed)
  }

  /// status はブランチを読む——名前・HEAD・upstream と先行/遅れ・rename の元パス。ユーザーの `status.aheadBehind=false`・
  /// `status.renames=false` でも数と rename は出る。detached・初回コミット前・upstream が消えた（数は不明）を区別する。
  func testStatusReadsTheBranchRegardlessOfUserSettings() throws {
    let git = try repo.open()
    XCTAssertTrue(repo.git(["config", "status.aheadBehind", "false"]).isSuccess)
    XCTAssertTrue(repo.git(["config", "status.renames", "false"]).isSuccess)
    repo.addOrigin()
    try repo.advanceOrigin(writing: "o.txt", "o\n")
    XCTAssertTrue(repo.git(["fetch", "-q"]).isSuccess)
    try repo.write("b.txt", "b\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "local"]).isSuccess)
    XCTAssertTrue(repo.git(["mv", "a.txt", "moved.txt"]).isSuccess)

    let status = try XCTUnwrap(self.status(git))
    XCTAssertEqual(
      status.branch,
      GitStatus.Branch(
        name: "main", commit: repo.head(),
        upstream: GitStatus.Upstream(
          name: "origin/main", divergence: GitStatus.Divergence(ahead: 1, behind: 1))))
    XCTAssertEqual(status.entries["moved.txt"]?.staged, .renamed)
    XCTAssertEqual(status.entries["moved.txt"]?.originalPath, "a.txt")

    XCTAssertTrue(repo.git(["update-ref", "-d", "refs/remotes/origin/main"]).isSuccess)
    XCTAssertEqual(
      self.status(git)?.branch?.upstream, GitStatus.Upstream(name: "origin/main", divergence: nil),
      "upstream が消えたら数は不明")

    XCTAssertTrue(repo.git(["checkout", "-q", "--detach"]).isSuccess)
    XCTAssertEqual(
      self.status(git)?.branch, GitStatus.Branch(name: nil, commit: repo.head(), upstream: nil))

    let fresh = try TempGitRepo(initialCommit: false)
    XCTAssertEqual(
      self.status(try fresh.open())?.branch,
      GitStatus.Branch(name: "main", commit: nil, upstream: nil))
  }

  /// 観測は index を書き換えない。stat だけ変わったファイル（同じ内容で mtime が違う）を見ても、
  /// キャッシュの更新で index を書き直さない——ユーザーが作業中のリポジトリを見るだけでロックを取らない。
  func testStatusDoesNotRewriteTheIndex() throws {
    let git = try repo.open()
    let index = repo.root + "/.git/index"
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSinceNow: -100)], ofItemAtPath: repo.root + "/a.txt")
    let before = try Data(contentsOf: URL(fileURLWithPath: index))

    XCTAssertNotNil(status(git))
    XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: index)), before)
  }

  /// index の OID は `git add` で変わり、blob はその版の生の中身。index に無い・競合中は引けない。
  func testIndexEntriesAndBlobFollowTheIndex() throws {
    let git = try repo.open()
    let before = try XCTUnwrap(indexEntries(git, ["a.txt", "missing.txt"]))
    XCTAssertEqual(before.count, 1)
    let oid = try XCTUnwrap(before["a.txt"])
    XCTAssertEqual(blob(git, oid).flatMap { String(data: $0, encoding: .utf8) }, "one\n")

    try repo.write("a.txt", "two\n")
    XCTAssertEqual(
      try XCTUnwrap(indexEntries(git, ["a.txt"]))["a.txt"], oid, "作業ツリーの編集では index は変わらない")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    let after = try XCTUnwrap(indexEntries(git, ["a.txt"]))["a.txt"]
    XCTAssertNotEqual(after, oid)
    XCTAssertEqual(
      blob(git, try XCTUnwrap(after)).flatMap { String(data: $0, encoding: .utf8) }, "two\n")
    XCTAssertEqual(try XCTUnwrap(indexEntries(git, [])), [:], "空の問い合わせは空")
    XCTAssertNil(blob(git, "0000000000000000000000000000000000000000"), "無い OID は nil")
  }

  /// blob は作業ツリーに出したときの中身——`.gitattributes` の eol と smudge filter がパスの属性で掛かる
  /// （git が clean と言う姿と同じ底）。属性の無いパスでは生の中身。
  func testBlobIsSmudgedAndEOLConvertedForItsPath() throws {
    let git = try repo.open()
    try repo.write(".gitattributes", "*.crlf text eol=crlf\n*.up filter=up\n")
    XCTAssertTrue(repo.git(["config", "filter.up.smudge", "tr a-z A-Z"]).isSuccess)
    try repo.write("b.crlf", "one\ntwo\n")
    try repo.write("c.up", "shout\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    let entries = try XCTUnwrap(indexEntries(git, ["b.crlf", "c.up"]))
    let crlf = try XCTUnwrap(entries["b.crlf"])
    let up = try XCTUnwrap(entries["c.up"])
    XCTAssertEqual(
      blob(git, crlf, path: "b.crlf").flatMap { String(data: $0, encoding: .utf8) },
      "one\r\ntwo\r\n",
      "eol=crlf が掛かる")
    XCTAssertEqual(
      blob(git, crlf, path: "plain.txt").flatMap { String(data: $0, encoding: .utf8) },
      "one\ntwo\n",
      "属性の無いパスでは生の中身")
    XCTAssertEqual(
      blob(git, up, path: "c.up").flatMap { String(data: $0, encoding: .utf8) }, "SHOUT\n",
      "smudge が掛かる")
  }

  /// ファイル名は pathspec として解釈しない——`:` 始まり（magic）・`[` `*`（glob）でもそのファイルの
  /// OID が引け、`:(` 始まりで git が fatal にならない（fatal だと根の全 baseline が凍る）。環境が
  /// `GIT_LITERAL_PATHSPECS` を持っていても（`:(literal)` ごと literal にされる）結果は同じ。大文字と小文字の違う綴りは、
  /// 区別しない規則のときだけ引け、求めた綴りの鍵で返る。
  func testIndexEntriesTakeFileNamesLiterally() throws {
    let git = try repo.open()
    let names = [":colon.txt", ":(x)weird.txt", "brackets[1].txt", "star*.txt", ":^neg.txt"]
    let decoys = ["brackets1.txt", "star1.txt"]
    for name in names + decoys { try repo.write(name, "\(name)\n") }
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)

    let entries = try XCTUnwrap(indexEntries(git, names))
    XCTAssertEqual(Set(entries.keys), Set(names), "5 つとも引け、glob が index にある囮に当たらない")

    setenv("GIT_LITERAL_PATHSPECS", "1", 1)
    defer { unsetenv("GIT_LITERAL_PATHSPECS") }
    XCTAssertEqual(
      try XCTUnwrap(indexEntries(git, names)).count, names.count, "環境の pathspec 設定に左右されない")
    setenv("GIT_ICASE_PATHSPECS", "1", 1)
    defer { unsetenv("GIT_ICASE_PATHSPECS") }
    XCTAssertNotNil(headEntries(git, ["a.txt"])?["a.txt"], "HEAD の版も、環境の大小無視の設定に左右されない")
    let uppercased = names.map { $0.uppercased() }
    XCTAssertEqual(
      try XCTUnwrap(indexEntries(git, uppercased)), [:],
      "区別する規則では、環境が大小無視の照合を求めていても当たらない")
    let ignoringCase = GitPathSpelling(ignoresCase: true)
    XCTAssertEqual(
      Set(try XCTUnwrap(indexEntries(git, uppercased, spelling: ignoringCase)).keys),
      Set(uppercased), "区別しない規則では、5 つとも求めた綴りの鍵で引ける")
    XCTAssertEqual(
      try XCTUnwrap(indexEntries(git, names, spelling: ignoringCase)), entries,
      "一致する綴りの結果は、規則に依らない")
  }

  /// サブモジュールの項目は、index・HEAD ともファイルと分けて、gitlink が指すコミットで返す。作業ツリーで取り出している
  /// コミットは、中のリポジトリの最上位がそのパスのときだけ引ける。
  func testVersionEntriesTellASubmoduleFromAFile() throws {
    try repo.addSubmodule("sub")
    let git = try repo.open()
    let commit = repo.git(["-C", "sub", "rev-parse", "HEAD"]).stdoutText.trimmingCharacters(
      in: .newlines)
    let index = try XCTUnwrap(indexVersions(git, ["sub", "a.txt"]))
    XCTAssertEqual(index["sub"], .submodule(commit))
    XCTAssertNotNil(files(index)?["a.txt"], "ファイルは blob")
    XCTAssertEqual(try XCTUnwrap(headVersions(git, ["sub"]))["sub"], .submodule(commit))
    XCTAssertEqual(submoduleHead(git, "sub"), commit)
    try FileManager.default.createDirectory(
      at: URL(fileURLWithPath: repo.root).appendingPathComponent("plain"),
      withIntermediateDirectories: true)
    XCTAssertNil(submoduleHead(git, "plain"), "親のリポジトリの HEAD を答えない")
  }

  /// HEAD の版は、ディスク上の NFD の綴りで問うても引ける（index と同じ照合）。
  func testHeadEntriesFindANameAskedInNFD() throws {
    let git = try repo.open()
    try repo.write("\u{304C}.txt", "ga\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "ga"]).isSuccess)
    let nfd = "\u{304B}\u{3099}.txt"
    XCTAssertEqual(try XCTUnwrap(headEntries(git, [nfd])).count, 1)
  }

  /// index の観測は作業ツリーに存在する `git add -N` を通常の空ファイルと区別して `.intentToAdd` で返す。
  func testIndexEntriesDistinguishIntentToAddFromEmptyFile() throws {
    let git = try repo.open()
    try repo.write("ita.txt", "hello\n")
    try repo.write("empty.txt", "")
    XCTAssertTrue(repo.git(["add", "-N", "ita.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["add", "empty.txt"]).isSuccess)
    let emptyOid = "e69de29bb2d1d6434b8b29ae775ad8c2e48c5391"

    let first = try XCTUnwrap(indexVersions(git, ["ita.txt", "empty.txt", "a.txt"]))
    XCTAssertEqual(first["ita.txt"], .intentToAdd(emptyOid))
    XCTAssertEqual(first["empty.txt"], .file(emptyOid))
    XCTAssertNotNil(files(first)?["a.txt"])

    // 作業ツリーを空にして `git add` すると同じ空 blob OID でも通常ファイルへ変わる。
    try repo.write("ita.txt", "")
    XCTAssertTrue(repo.git(["add", "ita.txt"]).isSuccess)
    let second = try XCTUnwrap(indexVersions(git, ["ita.txt"]))
    XCTAssertEqual(second["ita.txt"], .file(emptyOid))
  }

  private func status(_ git: GitRepo) -> GitStatus? {
    guard case .changed(let status) = read(git, comparedTo: nil) else { return nil }
    return status
  }

  private func read(_ git: GitRepo, comparedTo previous: GitStatus?) -> GitStatusRead? {
    var result: GitStatusRead?
    let done = expectation(description: "status")
    git.status(comparedTo: previous, spelling: .exact) {
      result = $0
      done.fulfill()
    }
    wait(for: [done], timeout: 20)
    return result
  }

  /// ファイルの項目の OID（サブモジュールは除く）。
  private func headEntries(_ git: GitRepo, _ paths: [String]) -> [String: String]? {
    files(headVersions(git, paths))
  }

  private func indexEntries(
    _ git: GitRepo, _ paths: [String], spelling: GitPathSpelling = .exact
  ) -> [String: String]? {
    files(indexVersions(git, paths, spelling: spelling))
  }

  private func files(_ entries: [String: GitVersionEntry]?) -> [String: String]? {
    entries?.compactMapValues {
      if case .file(let oid) = $0 { return oid }
      return nil
    }
  }

  private func headVersions(_ git: GitRepo, _ paths: [String]) -> [String: GitVersionEntry]? {
    var result: [String: GitVersionEntry]?
    let done = expectation(description: "ls-tree")
    git.headEntries(relativePaths: paths) {
      result = $0
      done.fulfill()
    }
    wait(for: [done], timeout: 20)
    return result
  }

  private func indexVersions(
    _ git: GitRepo, _ paths: [String], spelling: GitPathSpelling = .exact
  ) -> [String: GitVersionEntry]? {
    var result: [String: GitVersionEntry]?
    let done = expectation(description: "ls-files")
    git.indexEntries(relativePaths: paths, spelling: spelling) {
      result = $0
      done.fulfill()
    }
    wait(for: [done], timeout: 20)
    return result
  }

  private func submoduleHead(_ git: GitRepo, _ path: String) -> String? {
    var result: String?
    let done = expectation(description: "rev-parse")
    git.submoduleHead(relativePath: path) {
      result = $0
      done.fulfill()
    }
    wait(for: [done], timeout: 20)
    return result
  }

  private func blob(_ git: GitRepo, _ oid: String, path: String = "a.txt") -> Data? {
    var result: Data?
    let done = expectation(description: "cat-file")
    git.blob(oid: oid, relativePath: path) {
      result = $0
      done.fulfill()
    }
    wait(for: [done], timeout: 20)
    return result
  }
}
