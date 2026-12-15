import OrbeTestSupport
import XCTest

@testable import Orbe

/// コミットグラフ（実 git）: HEAD と upstream から届くコミットの題・指している local / remote のブランチ名・push 済みかが
/// 読め、件数を区切って読んでその先があるかも分かり、ユーザーの設定で出力が変わらない。HEAD の push 済みはグラフを通らず
/// 同じ定義で読める。
///
/// 壊れると何が起きるか。upstream にだけあるコミットが出ない・push 済みの印が嘘をつく・さらに表示が出ない・
/// `log.showSignature` の利用者で題が署名の行に化ける・push した直後に amend・取り消しが押せる。
final class GitRepoGraphTests: OrbeTestCase {
  private var repo: TempGitRepo!

  override func setUpWithError() throws {
    repo = try TempGitRepo()
  }

  private func graph(_ git: GitRepo, limit: Int = 50) -> GitCommitGraph? {
    var result: GitCommitGraph?
    let done = expectation(description: "graph")
    git.commitGraph(limit: limit) {
      result = $0
      done.fulfill()
    }
    wait(for: [done], timeout: 20)
    return result
  }

  private func headPush(_ git: GitRepo) -> (commit: String, isPushed: Bool)? {
    var result: (commit: String, isPushed: Bool)?
    let done = expectation(description: "headPush")
    git.headPush {
      result = $0
      done.fulfill()
    }
    wait(for: [done], timeout: 20)
    return result
  }

  private func commit(_ subject: String) {
    XCTAssertTrue(repo.git(["commit", "-q", "--allow-empty", "-m", subject]).isSuccess)
  }

  /// HEAD と upstream の両方から届くコミットが出て、push 済みかと指しているブランチが読める。
  func testTheDefaultRangeCoversHeadAndUpstream() throws {
    let git = try repo.open()
    let initial = repo.head()
    repo.addOrigin()
    try repo.advanceOrigin(writing: "o.txt", "o\n")
    XCTAssertTrue(repo.git(["fetch", "-q"]).isSuccess)
    commit("local")
    XCTAssertTrue(repo.git(["branch", "a,b"]).isSuccess)
    let local = repo.head()
    let remote = repo.git(["rev-parse", "origin/main"]).stdoutText
      .trimmingCharacters(in: .whitespacesAndNewlines)

    let commits = try XCTUnwrap(graph(git)).commits
    XCTAssertEqual(Set(commits.map(\.oid)), [local, remote, initial])
    let byOid = Dictionary(uniqueKeysWithValues: commits.map { ($0.oid, $0) })
    XCTAssertEqual(byOid[local]?.subject, "local")
    XCTAssertEqual(byOid[local]?.localBranches.sorted(), ["a,b", "main"])
    XCTAssertEqual(byOid[local]?.isPushed, false)
    XCTAssertEqual(byOid[remote]?.remoteBranches, ["origin/main"], "origin/HEAD は含まない")
    XCTAssertEqual(byOid[remote]?.isPushed, true)
    XCTAssertEqual(byOid[initial]?.isPushed, true)
  }

  /// 件数を区切って読み、その先があるかも分かる（件数を増やして読み直せば残りが出る）。remote 追跡ブランチが無ければ全部
  /// 「未 push」。初回コミット前は（失敗でなく）空。
  func testItReadsUpToALimitAndTellsWhetherMoreFollow() throws {
    let git = try repo.open()
    for index in 1...4 { commit("c\(index)") }

    let first = try XCTUnwrap(graph(git, limit: 2))
    XCTAssertEqual(first.commits.map(\.subject), ["c4", "c3"])
    XCTAssertTrue(first.hasMore)
    let all = try XCTUnwrap(graph(git, limit: 10))
    XCTAssertEqual(all.commits.map(\.subject), ["c4", "c3", "c2", "c1", "init"])
    XCTAssertFalse(all.hasMore)
    XCTAssertTrue(all.commits.allSatisfy { !$0.isPushed })

    let fresh = try TempGitRepo(initialCommit: false)
    XCTAssertEqual(graph(try fresh.open()), GitCommitGraph(commits: [], hasMore: false))
  }

  /// HEAD の push 済みは、グラフと同じ定義（どれかの remote 追跡ブランチから届く）で HEAD 1 件だけを読む。upstream が先に
  /// 進んでいても（グラフの先頭を upstream が占めても）HEAD のコミットで答える。初回コミット前は nil。
  func testHeadPushReadsOnlyTheHeadCommit() throws {
    let git = try repo.open()
    repo.addOrigin()
    commit("local")
    let local = repo.head()
    let unpushed = try XCTUnwrap(headPush(git))
    XCTAssertEqual(unpushed.commit, local)
    XCTAssertFalse(unpushed.isPushed)

    XCTAssertTrue(repo.git(["push", "-q"]).isSuccess)
    try repo.advanceOrigin(writing: "o.txt", "o\n")
    XCTAssertTrue(repo.git(["fetch", "-q"]).isSuccess)
    XCTAssertNotEqual(graph(git, limit: 1)?.commits.first?.oid, local, "前提: 先頭は upstream")
    let pushed = try XCTUnwrap(headPush(git))
    XCTAssertEqual(pushed.commit, local)
    XCTAssertTrue(pushed.isPushed)

    let fresh = try TempGitRepo(initialCommit: false)
    XCTAssertNil(headPush(try fresh.open()))
  }

  /// ユーザーの `log.showSignature`・色・出力の文字コードの設定で、出力が変わらない。
  func testUserLogSettingsDoNotChangeTheOutput() throws {
    let git = try repo.open()
    let key = TestScratch.caseDir.appendingPathComponent("signing-key").path
    let keygen = Process()
    keygen.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
    keygen.arguments = ["-q", "-t", "ed25519", "-N", "", "-f", key]
    try keygen.run()
    keygen.waitUntilExit()
    for args in [
      ["config", "gpg.format", "ssh"], ["config", "user.signingkey", key],
      ["config", "commit.gpgsign", "true"], ["config", "log.showSignature", "true"],
      ["config", "color.ui", "always"], ["config", "i18n.logOutputEncoding", "ISO-8859-1"],
      ["config", "log.decorate", "full"],
    ] {
      XCTAssertTrue(repo.git(args).isSuccess)
    }
    commit("signed é")

    let commits = try XCTUnwrap(graph(git)).commits
    XCTAssertEqual(commits.map(\.subject), ["signed é", "init"])
    XCTAssertEqual(commits.first?.oid, repo.head())
    XCTAssertEqual(commits.first?.author, "t")
    XCTAssertNotNil(commits.first?.authoredAt)
    XCTAssertEqual(commits.first?.isMerge, false)
  }

  /// マージコミットは通常リポジトリでも浅いクローン境界でも `isMerge == true` として返る。
  func testMergeCommitIsDetectedEvenAtShallowBoundary() throws {
    let bare = repo.addOrigin()
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    try repo.write("f.txt", "feat\n")
    XCTAssertTrue(repo.git(["add", "f.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "feat work"]).isSuccess)
    XCTAssertTrue(repo.git(["switch", "-q", "main"]).isSuccess)
    try repo.write("m.txt", "main\n")
    XCTAssertTrue(repo.git(["add", "m.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "main work"]).isSuccess)
    XCTAssertTrue(repo.git(["merge", "--no-ff", "-qm", "merge feat", "feat"]).isSuccess)
    XCTAssertTrue(repo.git(["push", "-q", "origin", "main"]).isSuccess)
    let mergeOid = repo.head()

    let full = try XCTUnwrap(graph(try repo.open())).commits
    XCTAssertEqual(full.first?.oid, mergeOid)
    XCTAssertEqual(full.first?.isMerge, true)
    XCTAssertEqual(full.dropFirst().first?.isMerge, false)

    // file:// URL 経由で --depth=1 クローンを作り、マージコミットを浅い境界にする。
    let shallowDir = TestScratch.caseDir.appendingPathComponent(
      "shallow-merge-\(UUID().uuidString)")
    XCTAssertTrue(
      GitRunner.shared.runSync(
        ["clone", "-q", "--depth=1", "file://" + bare, shallowDir.path], cwd: repo.dir.path
      ).isSuccess)
    let shallowGit = try openRepo(at: shallowDir.path)
    XCTAssertTrue(shallowGit.isShallowBoundary(mergeOid), "前提: マージコミットが浅い境界")
    let shallowCommits = try XCTUnwrap(graph(shallowGit)).commits
    XCTAssertEqual(shallowCommits.map(\.oid), [mergeOid])
    XCTAssertEqual(shallowCommits.first?.isMerge, true, "浅い境界でも生ヘッダからマージを補完する")

    // 非マージコミットが浅い境界の場合は isMerge == false のまま。
    try repo.write("plain.txt", "plain\n")
    XCTAssertTrue(repo.git(["add", "plain.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "plain commit"]).isSuccess)
    XCTAssertTrue(repo.git(["push", "-q", "origin", "main"]).isSuccess)
    let plainOid = repo.head()

    let shallowPlainDir = TestScratch.caseDir.appendingPathComponent(
      "shallow-plain-\(UUID().uuidString)")
    XCTAssertTrue(
      GitRunner.shared.runSync(
        ["clone", "-q", "--depth=1", "file://" + bare, shallowPlainDir.path], cwd: repo.dir.path
      ).isSuccess)
    let shallowPlainGit = try openRepo(at: shallowPlainDir.path)
    XCTAssertTrue(shallowPlainGit.isShallowBoundary(plainOid), "前提: 非マージコミットが浅い境界")
    let plainCommits = try XCTUnwrap(graph(shallowPlainGit)).commits
    XCTAssertEqual(plainCommits.map(\.oid), [plainOid])
    XCTAssertEqual(plainCommits.first?.isMerge, false, "非マージの浅い境界は isMerge == false")
  }

  /// リポジトリの読み取り自体が失敗した場合は、初回コミット前の確定 0 件と区別して nil を返す。
  func testReadFailureReturnsNilDistinctFromInitialEmptyGraph() throws {
    let git = try repo.open()
    let fresh = try TempGitRepo(initialCommit: false)
    XCTAssertEqual(
      graph(try fresh.open()), GitCommitGraph(commits: [], hasMore: false),
      "対: 初回コミット前は空グラフを返す")

    // HEAD を壊して git log / rev-parse とも管理外扱いのエラー（status 128）にする。
    let headFile = (git.gitDir as NSString).appendingPathComponent("HEAD")
    try Data("not-a-valid-head-entry\n".utf8).write(to: URL(fileURLWithPath: headFile))
    XCTAssertNil(graph(git), "読み取り失敗は空グラフではなく nil を返す")
  }

  /// encoding ヘッダ無しの非 UTF-8 著者・題名でも U+FFFD 置換で落ちずに読める。
  func testNonUTF8AuthorAndSubjectAreDecodedLossily() throws {
    let tree = repo.git(["rev-parse", "HEAD^{tree}"]).stdoutText
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let parent = repo.head()
    var raw = Data("tree \(tree)\nparent \(parent)\nauthor ".utf8)
    raw.append(contentsOf: [0x61, 0xFF, 0x62])  // 不正 UTF-8 バイトを含む著者
    raw.append(Data(" <a@example.com> 1700000000 +0000\n".utf8))
    raw.append(Data("committer t <t@example.com> 1700000000 +0000\n\n".utf8))
    raw.append(Data("subj ".utf8))
    raw.append(contentsOf: [0xFE, 0xFF])  // 不正 UTF-8 バイトを含む題名
    raw.append(Data("\n".utf8))
    let hashed = GitRunner.shared.runSync(
      ["hash-object", "-t", "commit", "-w", "--stdin"], cwd: repo.dir.path, stdin: raw)
    XCTAssertTrue(hashed.isSuccess)
    let oid = hashed.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
    XCTAssertTrue(repo.git(["reset", "-q", "--hard", oid]).isSuccess)

    let commits = try XCTUnwrap(graph(try repo.open())).commits
    let head = try XCTUnwrap(commits.first)
    XCTAssertEqual(head.oid, oid)
    XCTAssertEqual(head.author, "a\u{FFFD}b")
    XCTAssertEqual(head.subject, "subj \u{FFFD}\u{FFFD}")
    XCTAssertEqual(head.authoredAt, Date(timeIntervalSince1970: 1_700_000_000))
  }

  private func openRepo(at path: String) throws -> GitRepo {
    var opened: GitRepo?
    let done = expectation(description: "open \(path)")
    GitRepo.open(cwd: path) {
      opened = $0
      done.fulfill()
    }
    wait(for: [done], timeout: 20)
    return try XCTUnwrap(opened)
  }
}
