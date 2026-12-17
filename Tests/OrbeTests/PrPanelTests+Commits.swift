import OrbeTestSupport
import XCTest

@testable import Orbe

/// `PrPanel` のコミット列再構築・確定済み PR 切替検知（`settledState`）・列分離・`listState` の単体検証。
@MainActor
final class PrPanelCommitsTests: OrbeTestCase {
  private var repo: TempGitRepo!
  private var panel: PrPanel!
  private let me = GitHubRepoName(nameWithOwner: "me/r")
  private var open = true
  private var number = 9
  private var head = ""
  private var files = ["src/a/x.swift", "src/a/y.swift", "README.md"]
  private var commits: [GitHubPullRequestContent.Commit] = [
    .init(oid: "c1", headline: "一"), .init(oid: "c2", headline: "二"),
  ]
  private var commitCount: Int?
  private var holdsLookups = false
  private var heldLookups: [() -> Void] = []
  private var holdsContents = false
  private var heldContents: [() -> Void] = []

  override func setUpWithError() throws {
    repo = try TempGitRepo()
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    head = repo.head()
    panel = PrPanel(root: repo.root, source: makeSource())
    panel.isTracking = true
    panel.isShown = true
  }

  override func tearDown() {
    panel.isShown = false
    panel.isTracking = false
    super.tearDown()
  }

  private func makeSource() -> PullRequestSource {
    let ref = GitHubBranchRef(repo: me, branch: "feat")
    return PullRequestSource(
      branchPullRequests: { [unowned self] _, branch, completion in
        let answer = { [unowned self] in
          let pr = GitHubBranchPR(
            number: number, headRefName: "feat", state: "OPEN", baseRefName: "main",
            headRepository: me, url: "https://github.com/me/r/pull/\(number)")
          completion(
            GitHubBranchPullRequests(
              ledger: nil,
              branches: [branch: .gitHub(ref, pullRequests: .success(open ? [pr] : []))]))
        }
        if holdsLookups { heldLookups.append(answer) } else { answer() }
      },
      branchExists: { _, completion in completion(.success(true)) },
      content: { [unowned self] _, completion in
        let answer = { [unowned self] in
          completion(
            .success(
              GitHubPullRequestContent(
                nodeID: "PR_\(number)", number: number, title: "題",
                url: "https://github.com/me/r/pull/\(number)", isDraft: false, state: .open,
                body: "", author: "me", baseRefName: "main", headRefName: "feat",
                baseCommit: head, headCommit: head, commitCount: commitCount ?? commits.count,
                commits: commits,
                files: files.map {
                  .init(path: $0, change: .modified, isViewed: $0 == "src/a/x.swift")
                })))
        }
        if holdsContents { heldContents.append(answer) } else { answer() }
      },
      setViewed: { _, paths, _, completion in
        completion(GitHubViewedWrite(written: paths, failure: nil))
      },
      review: { [unowned self] _, completion in
        completion(
          .success(
            GitHubPullRequestReview(
              viewerIsAuthor: false, headCommit: head, pendingReview: nil, threads: [])))
      },
      writeReview: { _, _, pending, _, completion in
        completion(GitHubReviewWriteResult(pendingReview: pending, failure: nil))
      },
      reply: { _, _, _, _, _ in }, results: { _, _ in })
  }

  private func releaseLookups() {
    let pending = heldLookups
    heldLookups = []
    for item in pending { item() }
  }

  private func waitForContent() throws -> PullRequestState {
    pumpMain(until: { self.panel.state?.content != nil }, "前提: PR の中身が届く")
    return try XCTUnwrap(panel.state)
  }

  /// `settledState` は非 `.reading` の答えだけで更新され、初回オープンと `S1 -> .reading -> S1` では発火せず、
  /// `S1 -> S2`・`S1 -> .reading -> S2`・`S1 -> nil` を漏れなく捉える。
  func testSettledPullRequestSwitchDetectsAllTransitionsAcrossReading() throws {
    let s1 = try waitForContent()
    XCTAssertFalse(panel.consumePullRequestSwitch(), "初回オープンは切替ではない")

    // S1 -> .reading -> S1
    holdsLookups = true
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat-tmp"]).isSuccess)
    pumpMain(
      until: { if case .reading = self.panel.pullRequest.answer { true } else { false } },
      "前提: .reading に入る")
    XCTAssertFalse(panel.consumePullRequestSwitch())
    holdsLookups = false
    releaseLookups()
    pumpMain(until: { self.panel.state === s1 }, "前提: 同じ S1 へ戻る")
    XCTAssertFalse(panel.consumePullRequestSwitch(), "S1 -> .reading -> S1 は切替ではない")

    // S1 -> S2（直接切替）
    number = 10
    panel.refresh()
    pumpMain(
      until: { self.panel.state.map { $0 !== s1 } ?? false && self.panel.state?.content != nil },
      "前提: S2 へ直接切替")
    let s2 = try XCTUnwrap(panel.state)
    XCTAssertTrue(panel.consumePullRequestSwitch())
    XCTAssertFalse(panel.consumePullRequestSwitch(), "消費後は false に戻る")

    // S2 -> .reading -> S3
    holdsLookups = true
    number = 11
    XCTAssertTrue(repo.git(["switch", "-q", "feat"]).isSuccess)
    pumpMain(
      until: { if case .reading = self.panel.pullRequest.answer { true } else { false } },
      "前提: 再び .reading に入る")
    holdsLookups = false
    releaseLookups()
    pumpMain(
      until: { self.panel.state.map { $0 !== s2 } ?? false && self.panel.state?.content != nil },
      "前提: S3 が確定する")
    XCTAssertTrue(panel.consumePullRequestSwitch(), "S2 -> .reading -> S3 を検知する")

    // S3 -> nil（PR 消失）
    open = false
    panel.refresh()
    pumpMain(
      until: { if case .noPullRequest = self.panel.pullRequest.answer { true } else { false } },
      "前提: PR 無しへ遷移")
    XCTAssertTrue(panel.consumePullRequestSwitch(), "S3 -> nil を検知する")
  }

  /// 変更ファイル列の絞り込み打鍵ではコミット列を組み直さず、キャッシュ済み別 PR が同じ `(commits, commitCount)` を
  /// 持っていても直接切替でコミット列が空にならない。250 件超過時は先頭注記、マージコミットは `isMerge == true` を渡す。
  func testFilesAndCommitsRebuildIndependentlyAndPreserveLeadingNoteAndMerge() throws {
    commits = [
      .init(oid: "c1", headline: "通常コミット", author: "alice", isMerge: false),
      .init(oid: "c2", headline: "マージコミット", author: "bob", isMerge: true),
    ]
    commitCount = 255
    // 先に PR #12 の中身をキャッシュしておき、PR #9 から直接切替（content != nil のまま reset）させる。
    number = 12
    panel.refresh()
    pumpMain(
      until: {
        self.panel.state?.key.id.number == 12
          && self.panel.commitTree.leadingNote == .olderCommits(253)
      }, "前提: PR #12 をキャッシュ済み")
    let cachedS2 = try waitForContent()

    number = 9
    panel.refresh()
    pumpMain(
      until: {
        self.panel.state.map { $0 !== cachedS2 && $0.content != nil } ?? false
          && self.panel.commitTree.leadingNote == .olderCommits(253)
      }, "前提: PR #9 へ移る")

    XCTAssertEqual(panel.commitTree.commits.map(\.oid), ["c1", "c2"])
    XCTAssertEqual(panel.commitTree.commits.map(\.isMerge), [false, true])
    XCTAssertTrue(panel.commitTree.commits.allSatisfy { !$0.isUnpushed })
    XCTAssertFalse(panel.commitTree.hasMore)

    let commitsVersionBefore = panel.commitTree.rowsVersion
    panel.setFilterText("x.swift")
    panel.toggleUnviewedOnly()
    panel.toggleCommentedOnly()
    XCTAssertEqual(panel.commitTree.rowsVersion, commitsVersionBefore, "絞り込みではコミット列を再構築しない")

    number = 12
    panel.refresh()
    pumpMain(
      until: { self.panel.state === cachedS2 },
      "前提: 同じコミット列を持つキャッシュ済み別 PR へ直接切替")
    XCTAssertEqual(panel.commitTree.commits.map(\.oid), ["c1", "c2"], "別 PR でも空一覧にならない")
    XCTAssertEqual(panel.commitTree.leadingNote, .olderCommits(253))
  }

  /// コミットタブの `listState` はコミット 1 件以上で `.rows`、0 件確定で `.none`、読み込み中は `.coming` になる。
  func testCommitTabListStateReflectsRowsComingAndEmpty() throws {
    commits = []
    panel.refresh()
    pumpMain(until: { self.panel.state?.content?.commits.isEmpty == true }, "前提: 0 コミット PR 反映")
    panel.applyTab(.commits)
    XCTAssertEqual(panel.listState, .none)

    holdsLookups = true
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat-reading"]).isSuccess)
    pumpMain(
      until: { if case .reading = self.panel.pullRequest.answer { true } else { false } },
      "前提: worktree の PR 問い合わせ中 (.reading)")
    XCTAssertEqual(panel.listState, .coming)
    holdsLookups = false
    releaseLookups()
    pumpMain(until: { self.panel.state?.content != nil }, "前提: 問い合わせ完了")

    holdsContents = true
    number = 15
    panel.refresh()
    pumpMain(until: { self.panel.state?.isReading == true }, "前提: 次 PR の中身を読み込み中")
    XCTAssertEqual(panel.listState, .coming)

    commits = [.init(oid: "c9", headline: "新コミット")]
    holdsContents = false
    let pending = heldContents
    heldContents = []
    for item in pending { item() }
    pumpMain(until: { self.panel.commitTree.hasSelectableRows }, "コミット到着")
    XCTAssertEqual(panel.listState, .rows)
  }
}
