import OrbeTestSupport
import XCTest

@testable import Orbe

/// タスクに登録していない Issue・PR から、手元のブランチと用意の仕方を決めること（`WorktreeRepoFacts.plan(for:)`）。
/// Issue は `issue/<N>`、PR は head のブランチで、手元の remote と同名のローカルブランチの同一性を確かめてから決め、
/// 扱えない対象は理由つきで答えて worktree を作らない。
///
/// 壊れると何が起きるか: worktree パレットで Issue を選んで ↵ を押すと、既にある `issue/<N>` を開かずに同名の別物を
/// 作ろうとして失敗する。fork の構成で、自分の fork に push 済みの `issue/<N>` を開けないか、同僚の fork のブランチで
/// 作業が始まる。fork の main から出た PR で、自分の main の worktree が開く。自分の remote に無いリポジトリの
/// PR で、無関係なブランチから worktree ができる。
extension WorktreePaletteRemoteLedgerProviderTests {
  private struct NotPrepared: Error {
    let outcome: String
  }

  /// provider を読み込んで、対象の用意の仕方が決まるまで待つ。
  private func settledPlan(_ subject: WorktreeBranchSubject) throws -> (
    WorktreeBranchPlan, WorktreeRepoFacts
  ) {
    let (_, provider) = makeProvider()
    provider.load()
    XCTAssertTrue(
      waitUntil(20) {
        provider.facts.hasLandedGit && provider.facts.remoteFetchLanded
          && provider.facts.plan(for: subject) != .pending
      }, "前提: 用意の仕方が決まる")
    return (provider.facts.plan(for: subject), provider.facts)
  }

  /// 決まった用意の仕方で worktree を用意し、できた worktree のパスを返す。
  private func prepare(_ plan: WorktreeBranchPlan, base: WorktreeBase, in facts: WorktreeRepoFacts)
    throws -> String
  {
    let destination = try XCTUnwrap(plan.destination(base: base), "用意できる行き先になる")
    var outcome: WorktreeRepoFacts.PrepareOutcome?
    facts.prepareDirectory(for: destination) { outcome = $0 }
    XCTAssertTrue(waitUntil(30) { outcome != nil }, "用意が返る")
    switch outcome {
    case .resolved(.ready(let path))?, .created(let path, _)?: return path
    case let other: throw NotPrepared(outcome: String(describing: other))
    }
  }

  private func branch(at worktree: String) -> String {
    run(["rev-parse", "--abbrev-ref", "HEAD"], in: worktree).stdoutText
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private func issue(_ repository: String, _ number: Int) throws -> WorktreeBranchSubject {
    .issue(try XCTUnwrap(GitHubItemID(repo: repository, number: number)))
  }

  /// remote のブランチを fetch 済みの状態にする（remote 追跡 ref を手元に置く）。
  private func fetched(_ remoteBranch: String) {
    XCTAssertTrue(git(["update-ref", "refs/remotes/\(remoteBranch)", "HEAD"]).isSuccess)
  }

  // MARK: - Issue

  func testAnIssueReusesItsExistingBranch() throws {
    addRemote("origin", "me/r")
    XCTAssertTrue(git(["branch", "issue/221"]).isSuccess)

    let (plan, facts) = try settledPlan(try issue("me/r", 221))

    XCTAssertEqual(plan, .open(.localBranch(name: "issue/221")))
    let path = try prepare(plan, base: .defaultBranch, in: facts)
    XCTAssertEqual(branch(at: path), "issue/221")
  }

  /// 手元に無ければ、呼び出し元が決定の時点で渡すベースから `issue/<N>` を作る。
  func testAnIssueWithoutABranchCreatesItFromTheChosenBase() throws {
    addRemote("origin", "me/r")
    XCTAssertTrue(git(["commit", "-q", "--allow-empty", "-m", "base"]).isSuccess)
    XCTAssertTrue(git(["branch", "base"]).isSuccess)
    XCTAssertTrue(git(["commit", "-q", "--allow-empty", "-m", "later"]).isSuccess)

    let (plan, facts) = try settledPlan(try issue("me/r", 221))

    XCTAssertEqual(plan, .create(name: "issue/221"))
    let path = try prepare(plan, base: .ref("base"), in: facts)
    XCTAssertEqual(branch(at: path), "issue/221")
    XCTAssertEqual(
      run(["rev-parse", "HEAD"], in: path).stdoutText,
      git(["rev-parse", "base"]).stdoutText, "選んだベースから作る")
  }

  func testAnIssueOfARepositoryNotInTheRemotesIsUnavailable() throws {
    addRemote("origin", "me/r")

    let (plan, _) = try settledPlan(try issue("x/y", 5))

    XCTAssertEqual(plan, .unavailable(.noRemote(GitHubRepoName(nameWithOwner: "x/y"))))
    XCTAssertNil(plan.destination(base: .defaultBranch), "worktree を作らない")
  }

  /// fork の構成（origin が自分の fork、upstream が本体）では、本体の Issue のブランチを、自分が push する origin →
  /// Issue のリポジトリの upstream の順に探す。
  func testAnIssueBranchIsLookedUpInThePushRemoteThenInTheIssuesRepository() throws {
    addRemote("origin", "me/r")
    addRemote("upstream", "org/r")
    let subject = try issue("org/r", 12)
    fetched("upstream/issue/12")

    XCTAssertEqual(
      try settledPlan(subject).0,
      .open(.remoteBranch(name: "upstream/issue/12", existingWorktree: nil)),
      "Issue のリポジトリにだけあれば、それを開く")

    fetched("origin/issue/12")

    XCTAssertEqual(
      try settledPlan(subject).0,
      .open(.remoteBranch(name: "origin/issue/12", existingWorktree: nil)),
      "push 先にもあれば、push 先のほうを開く")
  }

  /// `remote.pushDefault` が origin 以外を指すなら、その remote が push 先。Issue のブランチも、`start_task` に
  /// 名前で渡したブランチ（タスクに Issue・PR が紐付いていないとき）も、その remote から開く。
  func testTheWorkBranchIsOpenedFromTheRemoteOfPushDefault() throws {
    addRemote("origin", "org/r")
    addRemote("fork", "me/r")
    XCTAssertTrue(git(["config", "remote.pushDefault", "fork"]).isSuccess)
    fetched("fork/issue/12")
    let opened = WorktreeBranchPlan.open(
      .remoteBranch(name: "fork/issue/12", existingWorktree: nil))

    XCTAssertEqual(try settledPlan(try issue("org/r", 12)).0, opened)
    XCTAssertEqual(try settledPlan(.named("issue/12", in: nil)).0, opened)
  }

  /// push 先でも Issue のリポジトリでもない remote（同僚の fork）にだけあるブランチは、Issue のブランチとして開かない。
  func testAnIssueBranchOnlyInAColleaguesForkIsNotOpened() throws {
    addRemote("origin", "me/r")
    addRemote("upstream", "org/r")
    addRemote("bob", "bob/r")
    fetched("bob/issue/12")

    let (plan, _) = try settledPlan(try issue("org/r", 12))

    XCTAssertEqual(plan, .unavailable(.cannotCreate("issue/12")))
  }

  // MARK: - PR

  /// head のリポジトリが push 先と一致するとき、ローカルブランチを開く。
  func testAPullRequestOpensTheLocalBranchOfItsHead() throws {
    addRemote("origin", "me/r")
    try answer("me/r", found: "me/r")
    XCTAssertTrue(git(["branch", "docs/readme-en"]).isSuccess)

    let (plan, facts) = try settledPlan(
      .pullRequest(number: 230, head: GitHubBranchRef(repo: mine, branch: "docs/readme-en")))

    XCTAssertEqual(plan, .open(.localBranch(name: "docs/readme-en")))
    let path = try prepare(plan, base: .defaultBranch, in: facts)
    XCTAssertEqual(branch(at: path), "docs/readme-en")
  }

  /// fork（別の remote）の main から出た PR は、自分の main とは別のブランチ。
  func testAPullRequestFromAForksBranchNamedLikeALocalOneIsUnavailable() throws {
    addRemote("origin", "me/r")
    addRemote("alice", "alice/r")
    try answer("me/r", found: "me/r")
    try answer("alice/r", found: "alice/r")
    let head = GitHubBranchRef(repo: GitHubRepoName(nameWithOwner: "alice/r"), branch: "main")

    let (plan, _) = try settledPlan(.pullRequest(number: 9, head: head))

    XCTAssertEqual(plan, .unavailable(.localBranchUnverified("main")))
    XCTAssertNil(plan.destination(base: .defaultBranch), "worktree を作らない")
  }

  /// 手元の remote に無いリポジトリの PR は、head と同じ名前のローカルブランチがあっても、扱えない理由を remote が
  /// 無いこととして答える（画面に出す理由で、直し方は「remote を足せば開ける」になる）。
  func testAPullRequestFromARepositoryNotInTheRemotesIsUnavailableForTheMissingRemote() throws {
    addRemote("origin", "me/r")
    try answer("me/r", found: "me/r")
    XCTAssertTrue(git(["branch", "fix"]).isSuccess)
    let fork = GitHubRepoName(nameWithOwner: "bob/r")

    let (plan, _) = try settledPlan(
      .pullRequest(number: 9, head: GitHubBranchRef(repo: fork, branch: "fix")))

    XCTAssertEqual(plan, .unavailable(.noRemote(fork)))
    XCTAssertNil(plan.destination(base: .defaultBranch), "worktree を作らない")
  }

  func testAPullRequestWhoseHeadRepositoryIsGoneIsUnavailable() throws {
    addRemote("origin", "me/r")

    let (plan, _) = try settledPlan(.pullRequest(number: 9, head: nil))

    XCTAssertEqual(plan, .unavailable(.headRepositoryGone))
  }
}
