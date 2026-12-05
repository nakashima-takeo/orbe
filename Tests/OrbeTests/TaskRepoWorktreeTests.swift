import OrbeTestSupport
import XCTest

@testable import Orbe

/// `start_task` のリポジトリの作業場の決定（`TaskRepoWorktree`）が、主が PR のタスクで head の取得の答えを待ち、
/// 届いた head のブランチの作業場を用意して答えること。取得が失敗しても決め直して必ず 1 度答えること。
///
/// 壊れると何が起きるか: エージェントが PR のタスクで start_task を呼ぶと、head と別のブランチの作業場か拒否が返る。
/// gh が遅れて失敗すると start_task が永久に応答せず、呼んだ claude がその後の Orbe のツールまで待たされる。
final class TaskRepoWorktreeTests: OrbeTestCase {
  /// 前提「head の答えを待っている」は、リポジトリの事実が出揃った直後に確かめる。行き先の判断は、事実が変わった知らせの
  /// 中で同期に下される、という前提に依る（答えを待たずに進む形へ判断を壊すと、この前提のアサートで落ちることを確かめて
  /// ある）。本番が判断を下す経路を変えたときは、確かめ直す。
  func testAFailedFetchOfThePullRequestHeadStillGetsAnAnswer() throws {
    // origin は手元の bare（fetch がすぐ着地し、GitHub でないので gh も問わない）。主の PR のリポジトリは upstream。
    let dir = TestScratch.caseDir.path
    let origin = (dir as NSString).appendingPathComponent("origin.git")
    let repo = (dir as NSString).appendingPathComponent("repo")
    for (args, cwd) in [
      (["init", "-q", "--bare", "-b", "main", origin], dir), (["clone", "-q", origin, repo], dir),
      (["config", "user.email", "t@example.com"], repo), (["config", "user.name", "t"], repo),
      (["commit", "-q", "--allow-empty", "-m", "a"], repo),
      (["push", "-q", "origin", "HEAD:main"], repo),
      (["remote", "add", "upstream", "https://github.com/o/n.git"], repo),
    ] {
      XCTAssertTrue(GitRunner.shared.runSync(args, cwd: cwd).isSuccess, args.joined(separator: " "))
    }
    var batch: (([GitHubItemID], GitHubItemsBatch?) -> Void)?
    var asked: [GitHubItemID] = []
    let items = GitHubItemCache(fetch: { ids, done in
      asked = ids
      batch = done
    })
    var draft = TaskDraft(title: "PR を直す")
    draft.links = [TaskLink(item: try XCTUnwrap(GitHubItemID(repo: "o/n", number: 7)), kind: .pr)]
    let task = try TaskStore(file: nil).add(draft)
    var facts: WorktreeRepoFacts?
    let start = TaskRepoWorktree(
      task: task, branch: nil, candidates: [repo], items: items,
      makeFacts: {
        let made = WorktreeRepoFacts(
          cwd: $0, localization: LocalizationStore(language: .en), worktreeTemplate: "")
        facts = made
        return made
      })
    var outcome: Result<TaskWorkplace, TaskStartFailure>?

    start.start { outcome = $0 }
    XCTAssertTrue(
      waitUntil(20) {
        facts?.remoteFetchLanded == true && facts?.probedGitHubState != nil
          && facts?.hasRemote(for: task.links[0].item.repo) == true
      }, "前提: リポジトリの事実が出揃い、head の答えだけを待つ")
    XCTAssertEqual(
      try XCTUnwrap(facts).taskTarget(TaskWorktreeInputs(task: task, items: items)),
      .branch(.pending),
      "前提: head の答えを待っている")
    XCTAssertNil(outcome, "前提: 作業場所を決めていない")
    batch?(asked, nil)

    XCTAssertTrue(waitUntil(20) { outcome != nil }, "取得が失敗しても答える")
    guard case .failure(.invalid(let message))? = outcome else {
      return XCTFail("決まらないので拒む: \(String(describing: outcome))")
    }
    XCTAssertTrue(message.contains("pass branch"), message)
  }

  /// head のリポジトリを指す remote が origin でなく、head のブランチが手元に無いときは、作成の直前にその remote から
  /// fetch して作業場を作る。
  func testAPullRequestTaskGetsTheHeadBranchWorkplaceOnceTheHeadArrives() throws {
    // origin は手元の bare（GitHub でないので gh も問わない）。主の PR のリポジトリは upstream（ssh の代役で手元に立てる）。
    let repo = try TempGitRepo()
    repo.addOrigin()
    let upstream = try LocalGitHubRemote(
      "o/n", as: "upstream", branches: ["feat"], in: repo.dir.path,
      scratch: TestScratch.caseDir.path)
    var batch: (([GitHubItemID], GitHubItemsBatch?) -> Void)?
    var asked: [GitHubItemID] = []
    let items = GitHubItemCache(fetch: { ids, done in
      asked = ids
      batch = done
    })
    let pullRequest = try XCTUnwrap(GitHubItemID(repo: "o/n", number: 7))
    var draft = TaskDraft(title: "PR を直す")
    draft.links = [TaskLink(item: pullRequest, kind: .pr)]
    let task = try TaskStore(file: nil).add(draft)
    var facts: WorktreeRepoFacts?
    let start = TaskRepoWorktree(
      task: task, branch: nil, candidates: [repo.root], items: items,
      makeFacts: {
        let made = WorktreeRepoFacts(
          cwd: $0, localization: LocalizationStore(language: .en),
          worktreeTemplate: "{parent}/wt-{slug}")
        facts = made
        return made
      })
    var outcome: Result<TaskWorkplace, TaskStartFailure>?

    start.start { outcome = $0 }
    XCTAssertTrue(
      waitUntil(20) { facts?.remoteFetchLanded == true && facts?.probedGitHubState != nil },
      "前提: リポジトリの事実が出揃う")
    XCTAssertNil(outcome, "前提: head が届くまで作業場を決めない")
    let head = GitHubBranchRef(repo: GitHubRepoName(nameWithOwner: "o/n"), branch: "feat")
    batch?(
      asked,
      GitHubItemsBatch(
        viewerLogin: nil,
        answers: [
          pullRequest: .found(
            GitHubItemSummary(
              title: "PR を直す", state: .open,
              pullRequest: GitHubItemSummary.PullRequest(
                isDraft: false, review: nil, checks: nil, author: nil, head: head)))
        ]))

    XCTAssertTrue(waitUntil(20) { outcome != nil }, "head が届いたら答える")
    guard case .success(let workplace)? = outcome else {
      return XCTFail("head のブランチの作業場を用意する: \(String(describing: outcome))")
    }
    XCTAssertTrue(workplace.created)
    XCTAssertTrue(upstream.wasFetched, "前提: fetch はローカルの upstream で済んだ")
    XCTAssertEqual(
      repo.git(["rev-parse", "--abbrev-ref", "HEAD"], in: workplace.path).stdoutText
        .trimmingCharacters(in: .whitespacesAndNewlines),
      "feat", "head のブランチを開く")
  }
}
