import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

extension EditorDiffListPullRequestTests {
  /// PR #1 とキャッシュ済み PR #2 を切り替えられるテスト用ホストを作る。
  func makeTwoPullRequestHost() throws -> TwoPullRequestHost {
    let repo = try TempGitRepo()
    let base = repo.head()
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    try Data("let first = 1\n".utf8).write(to: repo.dir.appendingPathComponent("first.swift"))
    XCTAssertTrue(repo.git(["add", "first.swift"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "add first.swift"]).isSuccess)
    let head = repo.head()
    let root = GitWorktreeRoot.root(of: repo.root)
    let gitHub1 = PullRequestFakeGitHub()
    let gitHub2 = PullRequestFakeGitHub()
    let makeContent: (Int, [String]) -> GitHubPullRequestContent = { number, paths in
      Self.makeHostContent(number: number, paths: paths, base: base, head: head, state: .open)
    }
    gitHub1.content = .success(makeContent(1, ["first.swift"]))
    gitHub2.content = .success(makeContent(2, ["second.swift"]))

    let box = ActiveNumberBox(number: 1)
    let source = makeSwitchableSource(box: box, gitHub1: gitHub1, gitHub2: gitHub2)
    let pr2 = try cachePullRequest(number: 2, root: root, source: source)
    _ = BranchPullRequest.shared(for: root, source: source)
    let tab = WorkspaceTab.alone(cwd: root, editorSurfaces: EditorSurfaces(queriesRoot: nil))
    let pane = tab.group.view.editor
    pane.configure(
      translucency: ChromeTranslucency(), localization: LocalizationStore(language: .ja),
      fontResolver: ChromeFontResolver(), sidebar: EditorSidebarState())
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 500), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.contentView = pane
    return TwoPullRequestHost(
      repo: repo, base: base, head: head, tab: tab, pane: pane, window: window, gitHub1: gitHub1,
      pr2: pr2, switchActive: { box.number = $0 })
  }

  static func makeHostContent(
    number: Int, paths: [String], base: String, head: String,
    state: GitHubItemSummary.State, viewed: Set<String> = []
  ) -> GitHubPullRequestContent {
    GitHubPullRequestContent(
      nodeID: "PR_\(number)", number: number, title: "PR #\(number)",
      url: "https://github.com/o/r/pull/\(number)", isDraft: false, state: state, body: "",
      author: "mio", baseRefName: "main", headRefName: "feat", baseCommit: base, headCommit: head,
      commitCount: 1, commits: [],
      files: paths.map { .init(path: $0, change: .modified, isViewed: viewed.contains($0)) })
  }

  private func makeSwitchableSource(
    box: ActiveNumberBox, gitHub1: PullRequestFakeGitHub, gitHub2: PullRequestFakeGitHub
  ) -> PullRequestSource {
    let me = GitHubRepoName(nameWithOwner: "o/r")
    let ref = GitHubBranchRef(repo: me, branch: "feat")
    let pick: (GitHubItemID) -> PullRequestFakeGitHub = { $0.number == 1 ? gitHub1 : gitHub2 }
    let byNode: (String) -> PullRequestFakeGitHub = { $0 == "PR_1" ? gitHub1 : gitHub2 }
    return PullRequestSource(
      branchPullRequests: { _, branch, completion in
        let pr = GitHubBranchPR(
          number: box.number, headRefName: "feat", state: "OPEN", baseRefName: "main",
          headRepository: me, url: "https://github.com/o/r/pull/\(box.number)")
        completion(
          GitHubBranchPullRequests(
            ledger: nil, branches: [branch: .gitHub(ref, pullRequests: .success([pr]))]))
      },
      branchExists: { _, completion in completion(.success(true)) },
      content: { id, completion in pick(id).source.content(id, completion) },
      setViewed: { viewed, paths, nodeID, completion in
        byNode(nodeID).source.setViewed(viewed, paths, nodeID, completion)
      },
      review: { id, completion in pick(id).source.review(id, completion) },
      writeReview: { write, nodeID, pending, commit, completion in
        byNode(nodeID).source.writeReview(write, nodeID, pending, commit, completion)
      },
      reply: { reply, nodeID, pending, commit, completion in
        byNode(nodeID).source.reply(reply, nodeID, pending, commit, completion)
      },
      results: { id, completion in pick(id).source.results(id, completion) })
  }

  private func cachePullRequest(number: Int, root: String, source: PullRequestSource) throws
    -> PullRequestState
  {
    let commonDir = GitRunner.shared.runSync(["rev-parse", "--git-common-dir"], cwd: root)
    let common = URL(
      fileURLWithPath: String(bytes: commonDir.stdout, encoding: .utf8)?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
      relativeTo: URL(fileURLWithPath: root)
    ).standardizedFileURL.path
    let key = PullRequestState.Key(
      commonDir: common, id: try XCTUnwrap(GitHubItemID(repo: "o/r", number: number)))
    let state = PullRequestState.shared(for: key, source: source)
    state.beginWatching()
    state.endWatching()
    XCTAssertNotNil(state.content, "前提: PR #\(number) の中身がキャッシュ済み")
    return state
  }
}

private final class ActiveNumberBox {
  var number: Int
  init(number: Int) { self.number = number }
}

@MainActor struct TwoPullRequestHost {
  let repo: TempGitRepo
  let base: String
  let head: String
  let tab: WorkspaceTab
  let pane: EditorPaneView
  let window: NSWindow
  let gitHub1: PullRequestFakeGitHub
  let pr2: PullRequestState
  let switchActive: (Int) -> Void

  func makeContent(_ number: Int, _ paths: [String]) -> GitHubPullRequestContent {
    EditorDiffListPullRequestTests.makeHostContent(
      number: number, paths: paths, base: base, head: head, state: .open)
  }

  func makeContentAt(
    _ number: Int, _ paths: [String], _ commit: String, _ state: GitHubItemSummary.State,
    viewed: Set<String> = []
  ) -> GitHubPullRequestContent {
    EditorDiffListPullRequestTests.makeHostContent(
      number: number, paths: paths, base: base, head: commit, state: state, viewed: viewed)
  }

  func makeContentWithState(
    _ number: Int, _ paths: [String], _ state: GitHubItemSummary.State
  ) -> GitHubPullRequestContent {
    makeContentAt(number, paths, head, state)
  }

  func cleanup() {
    window.contentView = nil
    tab.group.editor.closeDiff(on: .pullRequest)
    pane.pullRequest.isShown = false
    pane.pullRequest.isTracking = false
  }
}
