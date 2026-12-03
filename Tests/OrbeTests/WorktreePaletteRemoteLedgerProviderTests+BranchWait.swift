import OrbeTestSupport
import XCTest

@testable import Orbe

/// Issue・PR のブランチを手元で見つけるまでの待ちと、PR の head と同じ名前のローカルブランチの扱い
/// （`WorktreeRepoFacts.plan(for:)`）。ブランチが手元に無い間は提示時の fetch の着地まで、PR の head と同名の
/// ローカルブランチは同一性（push 先の remote の正式名＋名前）が分かるまで用意の仕方を決めない。
///
/// 壊れると何が起きるか: 同僚の新しい PR から作業を始めると、fetch が着地する前に「見つからない」で決まる。Issue では
/// push 済みの issue/<N> と分岐した同名のブランチを切る。gh の無い環境で、PR の head と同名の自分のブランチを
/// 確かめないまま開く。origin の URL が改名前の名前だと、本体のリポジトリの Issue を扱えない。
extension WorktreePaletteRemoteLedgerProviderTests {
  /// `repository`（owner/name）の github.com の origin（`ssh://git@github.com/<repository>.git`）を、ローカルの
  /// bare リポジトリで立てる。ssh は起こさない: リポジトリの `core.sshCommand` を、git が渡す upload-pack の
  /// コマンドを bare リポジトリに向けて走らせるスクリプトにする（`ssh.variant=simple` で ssh の選択肢を付けさせ
  /// ない）。台帳は insteadOf を展開した後の URL を読むので、insteadOf ではローカルへ向けられない。main を置き、
  /// `branches` を main から切る。
  private func serveOrigin(_ repository: String, branches: [String] = []) throws {
    let bare = dir.appendingPathComponent("origin.git").path
    XCTAssertTrue(run(["init", "-q", "--bare", "-b", "main", bare], in: dir.path).isSuccess)
    XCTAssertTrue(git(["push", "-q", bare, "main"]).isSuccess)
    for branch in branches {
      XCTAssertTrue(run(["branch", branch, "main"], in: bare).isSuccess)
    }
    let ssh = dir.appendingPathComponent("local-ssh").path
    try write(
      """
      #!/bin/sh
      echo "$@" >> "\(sshLog)"
      for last; do :; done
      exec sh -c "$(printf '%s' "$last" | sed "s#'/\(repository).git'#'\(bare)'#")"
      """, to: ssh)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ssh)
    XCTAssertTrue(
      git(["remote", "add", "origin", "ssh://git@github.com/\(repository).git"]).isSuccess)
    XCTAssertTrue(git(["config", "core.sshCommand", ssh]).isSuccess)
    XCTAssertTrue(git(["config", "ssh.variant", "simple"]).isSuccess)
  }

  /// `serveOrigin` の ssh の代役が受けた呼び出し。fetch がネットワークに出ず代役を通ったことを確かめる。
  private var sshLog: String { dir.appendingPathComponent("local-ssh.log").path }

  private func fetchWentThroughTheLocalOrigin() -> Bool {
    (try? String(contentsOfFile: sshLog, encoding: .utf8))?.contains("github.com") == true
  }

  /// 提示時の fetch を `releaseFetch()` まで着地させない（origin の upload-pack を門で止める）。
  private func holdFetch() throws {
    let gate = dir.appendingPathComponent("fetch-gate").path
    let wrapper = dir.appendingPathComponent("held-upload-pack").path
    try FileManager.default.createDirectory(atPath: gate, withIntermediateDirectories: true)
    try write(
      "#!/bin/sh\nwhile [ -d \"\(gate)\" ]; do sleep 0.05; done\nexec git-upload-pack \"$@\"\n",
      to: wrapper)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapper)
    XCTAssertTrue(git(["config", "remote.origin.uploadpack", wrapper]).isSuccess)
  }

  private func releaseFetch() throws {
    try FileManager.default.removeItem(at: dir.appendingPathComponent("fetch-gate"))
  }

  /// 開いて、git の一覧が届くまで待つ。
  private func load() -> WorktreeRepoFacts {
    let (_, provider) = makeProvider()
    provider.load()
    XCTAssertTrue(waitUntil(20) { provider.facts.hasLandedGit }, "前提: 一覧が届く")
    return provider.facts
  }

  private func pullRequest(_ number: Int, head: GitHubBranchRef) -> WorktreeBranchSubject {
    .pullRequest(number: number, head: head)
  }

  private func issue(_ repository: String, _ number: Int) throws -> WorktreeBranchSubject {
    .issue(try XCTUnwrap(GitHubItemID(repo: repository, number: number)))
  }

  // MARK: - 手元に無いブランチは fetch の着地まで待つ

  func testAPullRequestBranchOnlyOnTheServerWaitsForTheFetchThenOpensIt() throws {
    try serveOrigin("me/r", branches: ["feat"])
    try answer("me/r", found: "me/r")
    try holdFetch()
    let facts = load()
    let subject = pullRequest(230, head: GitHubBranchRef(repo: mine, branch: "feat"))

    XCTAssertFalse(facts.remoteFetchLanded, "前提: fetch はまだ着地していない")
    XCTAssertEqual(facts.plan(for: subject), .pending, "手元に無いブランチは fetch の着地まで決めない")

    try releaseFetch()

    XCTAssertTrue(waitUntil(20) { facts.plan(for: subject) != .pending })
    XCTAssertTrue(fetchWentThroughTheLocalOrigin(), "前提: fetch はローカルの origin で済んだ")
    XCTAssertEqual(
      facts.plan(for: subject), .open(.remoteBranch(name: "origin/feat", existingWorktree: nil)),
      "届いたブランチを開く")
  }

  /// 着地しても見つからなければ、見つからない理由で決まる。
  func testAPullRequestBranchMissingEvenAfterTheFetchIsNotFound() throws {
    try serveOrigin("me/r")
    try answer("me/r", found: "me/r")
    try holdFetch()
    let facts = load()
    let subject = pullRequest(230, head: GitHubBranchRef(repo: mine, branch: "gone"))
    XCTAssertEqual(facts.plan(for: subject), .pending, "前提: 着地まで決めない")

    try releaseFetch()

    XCTAssertTrue(waitUntil(20) { facts.plan(for: subject) != .pending })
    XCTAssertTrue(fetchWentThroughTheLocalOrigin(), "前提: fetch はローカルの origin で済んだ")
    XCTAssertEqual(facts.plan(for: subject), .unavailable(.notFound("gone")))
  }

  /// fork の構成（origin が自分の fork、upstream が Issue のリポジトリ）。push 先の origin の issue/<N> がまだ手元に
  /// 無ければ、upstream の issue/<N> が手元にあっても提示時の fetch の着地まで決めない。
  func testAnIssueBranchNotYetFetchedFromThePushRemoteWaitsForTheFetchThenOpensIt() throws {
    try serveOrigin("me/r", branches: ["issue/12"])
    addRemote("upstream", "org/r")
    XCTAssertTrue(git(["update-ref", "refs/remotes/upstream/issue/12", "HEAD"]).isSuccess)
    try holdFetch()
    let facts = load()
    let subject = try issue("org/r", 12)
    XCTAssertEqual(
      facts.plan(for: subject), .pending, "push 先のブランチが手元に無い間は、fetch の着地まで決めない")

    try releaseFetch()

    XCTAssertTrue(waitUntil(20) { facts.plan(for: subject) != .pending })
    XCTAssertTrue(fetchWentThroughTheLocalOrigin(), "前提: fetch はローカルの origin で済んだ")
    XCTAssertEqual(
      facts.plan(for: subject),
      .open(.remoteBranch(name: "origin/issue/12", existingWorktree: nil)),
      "push 済みのブランチを開く（upstream のブランチも、同名の新しいブランチも選ばない）")
  }

  // MARK: - PR の head と同じ名前のローカルブランチ

  /// 同一性は gh の確認と remote の正式名が要る。届くまでは決めず、届いたら head と同じブランチを開く。
  func testALocalHeadBranchWaitsForTheCanonicalNameThenOpensIt() throws {
    addRemote("origin", "me/r")
    try answer("me/r", found: "me/r")
    try gate("resolve")
    XCTAssertTrue(git(["branch", "docs/readme-en"]).isSuccess)
    let facts = load()
    let subject = pullRequest(230, head: GitHubBranchRef(repo: mine, branch: "docs/readme-en"))
    XCTAssertTrue(waitUntil(20) { calls("R").contains("me/r") }, "前提: 正式名を問い合わせている")
    XCTAssertEqual(facts.plan(for: subject), .pending, "正式名が届くまで決めない")

    try ungate("resolve")

    XCTAssertTrue(waitUntil(20) { facts.plan(for: subject) != .pending })
    XCTAssertEqual(facts.plan(for: subject), .open(.localBranch(name: "docs/readme-en")))
  }

  /// gh が使えなければ同一性を確かめられないので、PR の head と同名のローカルブランチは使わない（PR の自動の
  /// 結び付けと同じ側）。Issue の issue/<N> は名前で決まるので、gh が無くても使う。
  func testWithoutGhAPullRequestDoesNotUseTheSameNamedBranchButAnIssueUsesItsBranchByName() throws {
    addRemote("origin", "me/r")
    ShellPATH.shared = ShellPATH(probe: { "/usr/bin:/bin" })
    XCTAssertTrue(git(["branch", "docs/readme-en"]).isSuccess)
    XCTAssertTrue(git(["branch", "issue/221"]).isSuccess)
    let facts = load()
    let pullRequest = pullRequest(
      230, head: GitHubBranchRef(repo: mine, branch: "docs/readme-en"))
    let issue = try issue("me/r", 221)

    XCTAssertTrue(
      waitUntil(20) {
        facts.remoteFetchLanded && facts.plan(for: pullRequest) != .pending
          && facts.plan(for: issue) != .pending
      })

    XCTAssertEqual(
      facts.plan(for: pullRequest), .unavailable(.localBranchUnverified("docs/readme-en")),
      "PR: 同名のブランチを使わない")
    XCTAssertEqual(
      facts.plan(for: issue), .open(.localBranch(name: "issue/221")), "Issue: 名前で決まる")
  }

  // MARK: - 正式名

  /// origin の URL が改名前の名前でも、正式名で本体のリポジトリと分かれば扱える。正式名が届くまでは決めない。
  func testAnIssueMatchedOnlyByTheCanonicalNameWaitsForItThenCreatesItsBranch() throws {
    addRemote("origin", "me/old-name")
    try answer("me/old-name", found: "me/r")
    try gate("resolve")
    let facts = load()
    let subject = try issue("me/r", 221)
    XCTAssertTrue(waitUntil(20) { calls("R").contains("me/old-name") }, "前提: 正式名を問い合わせている")
    XCTAssertEqual(facts.plan(for: subject), .pending, "正式名が届くまで決めない")

    try ungate("resolve")

    XCTAssertTrue(
      waitUntil(20) { facts.remoteFetchLanded && facts.plan(for: subject) != .pending })
    XCTAssertEqual(facts.plan(for: subject), .create(name: "issue/221"))
  }
}
