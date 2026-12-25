import OrbeTestSupport
import XCTest

@testable import Orbe

extension EditorDiffTests {
  private final class Reply {
    var content: GitHubPullRequestContent?
    var requests = 0
  }

  private func content(base: String, head: String, number: Int = 5) -> GitHubPullRequestContent {
    GitHubPullRequestContent(
      nodeID: "PR_1", number: number, title: "題", url: "https://github.com/me/r/pull/\(number)",
      isDraft: false,
      state: .open, body: "", author: "me", baseRefName: "main", headRefName: "feat",
      baseCommit: base, headCommit: head, commitCount: 1, commits: [],
      files: [.init(path: "b.txt", change: .renamed, isViewed: false)])
  }

  private func pullRequestTab() -> (WorkspaceTab, NSWindow) {
    XCTAssertTrue(
      repo.git(["symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/trunk"]).isSuccess)
    _ = BranchPullRequest.shared(
      for: GitWorktreeRoot.root(of: repo.root),
      source: PullRequestSource(
        branchPullRequests: { _, _, _ in }, branchExists: { _, _ in }, content: { _, _ in },
        setViewed: { _, _, _, _ in }, review: { _, _ in }, writeReview: { _, _, _, _, _ in },
        reply: { _, _, _, _, _ in },
        results: { _, _ in }))
    let hosted = tab()
    hosted.0.group.editor.selectScreen(.pullRequest)
    return hosted
  }

  private func pullRequest(_ reply: Reply, number: Int = 5) throws -> PullRequestState {
    let state = PullRequestState.shared(
      for: PullRequestState.Key(
        commonDir: repo.root + "/.git",
        id: try XCTUnwrap(GitHubItemID(repo: "me/r", number: number))),
      source: PullRequestSource(
        branchPullRequests: { _, _, _ in }, branchExists: { _, _ in },
        content: { _, completion in
          reply.requests += 1
          completion(reply.content.map { .success($0) } ?? .failure(.reason("")))
        },
        setViewed: { _, _, _, _ in }, review: { _, _ in }, writeReview: { _, _, _, _, _ in },
        reply: { _, _, _, _, _ in },
        results: { _, _ in }))
    state.attach(repo: try repo.open(), fetchRemote: nil, headRemote: nil)
    return state
  }

  func testAPullRequestDiffComparesTheMergeBaseAndFollowsANewHead() throws {
    let base = repo.head()
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    XCTAssertTrue(repo.git(["mv", "a.txt", "b.txt"]).isSuccess)
    try repo.write("b.txt", "one\ntwo\nTHREE\nfour\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "rename and change"]).isSuccess)
    let head = repo.head()
    XCTAssertTrue(repo.git(["switch", "-q", "main"]).isSuccess)
    let reply = Reply()
    reply.content = content(base: base, head: head)
    let state = try pullRequest(reply)
    let (tab, _) = pullRequestTab()

    let diff = try tab.group.editor.openDiff(id("b.txt", .pullRequest(state)))

    waitRows(diff, "元のパスと比べた 1 行の変更") { self.removedLines($0) == [2] }
    XCTAssertFalse(diff.isSubmodule, "通常ファイルの PR 差分では isSubmodule が false")
    XCTAssertNil(diff.document, "新しい側は版の本文で、作業ツリーの文書ではない")
    diff.newSurface?.placeView.perform(Selector(("insertText:")), with: "x")
    XCTAssertEqual(diff.newRevision?.text.lineCount, 5, "打鍵で本文が変わらない")

    XCTAssertTrue(repo.git(["switch", "-q", "feat"]).isSuccess)
    try repo.write("b.txt", "one\ntwo\nTHREE\nfour\nfive\n")
    XCTAssertTrue(repo.git(["commit", "-qam", "push"]).isSuccess)
    let pushed = repo.head()
    reply.content = content(base: base, head: pushed)
    state.reload()
    waitRows(diff, "新しい先頭で作り直す") { _ in diff.newRevision?.text.lineCount == 6 }
    XCTAssertEqual(diff.revisionHunks.count, 2, "変えた行と足した行")
  }

  func testAPullRequestDiffThatFailedToReadARevisionReadsItAgainOnReload() throws {
    try repo.write(".gitattributes", "*.bad filter=bad\n")
    try repo.write("x.bad", "one\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "bad"]).isSuccess)
    let base = repo.head()
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    try repo.write("x.bad", "two\n")
    XCTAssertTrue(repo.git(["commit", "-qam", "change"]).isSuccess)
    let head = repo.head()
    XCTAssertTrue(repo.git(["switch", "-q", "main"]).isSuccess)
    XCTAssertTrue(repo.git(["config", "filter.bad.smudge", "false"]).isSuccess)
    XCTAssertTrue(repo.git(["config", "filter.bad.required", "true"]).isSuccess)
    let reply = Reply()
    reply.content = content(base: base, head: head)
    let state = try pullRequest(reply)
    let (tab, _) = pullRequestTab()
    let diff = try tab.group.editor.openDiff(id("x.bad", .pullRequest(state)))
    pumpMain(until: { diff.content == .unavailable(.failed) }, "前提: 版の本文を読めない")

    XCTAssertTrue(repo.git(["config", "filter.bad.smudge", "cat"]).isSuccess)
    state.reload()
    waitRows(diff, "読み直して diff を出す") { self.removedLines($0) == [0] }
  }

  func testAPullRequestDiffThatCannotBeShownSaysWhy() throws {
    let (tab, _) = pullRequestTab()
    let pane = tab.group.view.editor
    let reply = Reply()
    reply.content = content(base: repo.head(), head: repo.head())
    let nowhere = try tab.group.editor.openDiff(
      id("nope.txt", .pullRequest(try pullRequest(reply))))
    pumpMain(until: { pane.diffNotice == .editorDiffNowherePullRequest }, "どちらの側にもない")
    XCTAssertEqual(nowhere.content, .unavailable(.nowhere))

    let missing = Reply()
    missing.content = content(base: repo.head(), head: String(repeating: "0", count: 40), number: 6)
    _ = try tab.group.editor.openDiff(
      id("a.txt", .pullRequest(try pullRequest(missing, number: 6))))
    pumpMain(
      until: { pane.diffNotice == .editorDiffPullRequestCommitsMissing }, "コミットを取得できない")
  }

  func testOpeningAPullRequestDiffThatIsAlreadyWatchedDoesNotAskGitHubAgain() throws {
    let base = repo.head()
    try repo.write("a.txt", "changed\n")
    XCTAssertTrue(repo.git(["commit", "-qam", "change"]).isSuccess)
    let reply = Reply()
    reply.content = content(base: base, head: repo.head())
    let state = try pullRequest(reply)
    state.beginWatching()
    addTeardownBlock { @MainActor in state.endWatching() }
    pumpMain(until: { reply.requests == 1 }, "前提: ほかの者が見始めて読んだ")
    let (tab, _) = pullRequestTab()

    let diff = try tab.group.editor.openDiff(id("a.txt", .pullRequest(state)))

    waitRows(diff, "先に読んである中身で出る") { _ in diff.newRevision != nil }
    XCTAssertEqual(reply.requests, 1, "開いても問い直さない")
  }

  func testAPullRequestDiffReadsGitHubOnlyWhileItIsShown() throws {
    let base = repo.head()
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    let first = "one\ntwo\nTHREE\nfour\n"
    try repo.write("a.txt", first)
    XCTAssertTrue(repo.git(["commit", "-qam", "change"]).isSuccess)
    let reply = Reply()
    reply.content = content(base: base, head: repo.head())
    let state = try pullRequest(reply)
    let (tab, _) = pullRequestTab()
    let diff = try tab.group.editor.openDiff(id("a.txt", .pullRequest(state)))
    pumpMain(until: { self.text(diff.newRevision) == first }, "前提: 本体に出た diff が中身を読む")
    XCTAssertEqual(reply.requests, 1)

    tab.group.editor.selectScreen(.files)
    let pushed = "one\ntwo\nTHREE\nfour\nfive\n"
    try repo.write("a.txt", pushed)
    XCTAssertTrue(repo.git(["commit", "-qam", "push"]).isSuccess)
    reply.content = content(base: base, head: repo.head())
    state.reload()
    XCTAssertEqual(reply.requests, 1, "Files の画面の間は読まない")
    XCTAssertEqual(text(diff.newRevision), first, "古い両端のまま残る")

    tab.group.editor.selectScreen(.pullRequest)
    pumpMain(until: { self.text(diff.newRevision) == pushed }, "出し直すと読み直し、新しい両端になる")
    XCTAssertEqual(reply.requests, 2)

    tab.group.view.show(.tab, animated: false)
    tab.group.view.layoutSubtreeIfNeeded()
    state.reload()
    XCTAssertEqual(reply.requests, 2, "エディターを閉じている間は読まない")
    tab.group.view.show(.editor, animated: false)
    tab.group.view.layoutSubtreeIfNeeded()
    pumpMain(until: { reply.requests == 3 }, "エディターを開き直すと読み直す")
  }
}
