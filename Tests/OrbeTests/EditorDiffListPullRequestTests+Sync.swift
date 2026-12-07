import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// PR 概要の一覧の他画面復帰同期・一覧外パスへのスレッド reveal フォールバック・キャッシュ済み PR 切替時の左列選択同期。
///
/// 壊れると何が起きるか。他画面にいる間に並び順や変更ファイルが変わったあと PR 画面へ戻ると古い一覧のまま残る。
/// 版揃え中などで一覧に無いパスのスレッドを押すと移動せず無反応で終わる。キャッシュ済み別 PR へ切り替わった自動表示で
/// 左列が未選択のままになる。
extension EditorDiffListPullRequestTests {
  /// 他画面へ移っている間にツリー・リスト表示が変わってから PR 画面へ戻ると、保持中の概要一覧の並び順が同期される。
  func testReturningFromAnotherScreenSyncsHeldOverviewListOrder() throws {
    let pane = scene.pane
    let editor = scene.group.editor
    let state = try XCTUnwrap(scene.panel.state)
    let treeOrder = state.changedFiles.order(asTree: true).files.map(\.path)
    let listOrder = state.changedFiles.order(asTree: false).files.map(\.path)
    XCTAssertNotEqual(treeOrder, listOrder, "前提: ツリーとリストで並びが違う")
    XCTAssertEqual(list.files.map(\.path), treeOrder, "前提: ツリー順で開いている")

    editor.selectScreen(.files)
    XCTAssertNil(pane.diffList, "前提: 他画面にいる間は本体に概要一覧が出ていない")
    pane.sidebar.setPullRequestFilesAsTree(false)
    nextTurn()

    editor.selectScreen(.pullRequest)
    XCTAssertIdentical(pane.diffList, list, "保持していた概要一覧へ戻る")
    XCTAssertEqual(list.files.map(\.path), listOrder, "他画面からの復帰時に並び順が同期される")
  }

  /// 他画面にいる間に変更ファイル一覧の内容が変わってから PR 画面へ戻ると、保持中の概要一覧のファイル列が同期される。
  func testReturningFromAnotherScreenSyncsHeldOverviewListChangedFiles() throws {
    let env = try makeTwoPullRequestHost()
    defer { env.cleanup() }
    let pane = env.pane
    let editor = env.tab.group.editor
    editor.selectScreen(.pullRequest)
    pane.layoutSubtreeIfNeeded()
    pumpMain(
      until: { pane.pullRequest.state?.content?.number == 1 && pane.diffList != nil },
      "前提: PR #1 の概要一覧が出る")
    let held = try XCTUnwrap(pane.diffList)
    XCTAssertEqual(held.files.map(\.path), ["first.swift"], "前提: 初期の変更ファイルは 1 件")

    let state = try XCTUnwrap(pane.pullRequest.state)
    // 別の面が同じ PR 状態を見続けている間に変更ファイルが増えた想定（復帰時に再読込が走らない条件）。
    state.beginWatching()
    defer { state.endWatching() }
    editor.selectScreen(.files)
    XCTAssertNil(pane.diffList, "前提: 他画面にいる間は概要一覧が出ていない")
    env.gitHub1.content = .success(env.makeContent(1, ["first.swift", "added.swift"]))
    state.reload()
    pumpMain(
      until: { state.changedFiles.list.files.count == 2 },
      "前提: 他画面にいる間に変更ファイルが 2 件へ更新される")

    editor.selectScreen(.pullRequest)
    XCTAssertIdentical(pane.diffList, held, "保持していた概要一覧へ戻る")
    XCTAssertEqual(
      held.files.map(\.path), ["added.swift", "first.swift"],
      "他画面からの復帰時に変更ファイル一覧が同期される")
  }

  /// 一覧にまだ含まれないパスのスレッド（版を揃える読みの途中など）へ reveal すると、黙って戻らず個別 diff を開いて見せる。
  func testRevealFallsBackToSingleDiffWhenPathIsNotInOverviewList() throws {
    let pane = scene.pane
    let missing = PullRequestState.UnresolvedThread(
      thread: "T_aligning", comment: "C_aligning", path: "src/NewDuringAlign.swift",
      lines: .at(.new, 1), author: "sora", firstLine: "追加直後のファイルへのコメント",
      createdAt: Date(timeIntervalSince1970: 0), isPlaceable: true)
    XCTAssertFalse(
      list.files.contains { $0.path == missing.path }, "前提: 概要の一覧にそのパスは無い")

    scene.panel.showThread(missing)
    let opened = try XCTUnwrap(pane.diff, "一覧に無いパスは個別 diff を開く")
    XCTAssertEqual(opened.id.path, missing.path)
    XCTAssertEqual(opened.comments?.revealRequest?.thread, "T_aligning", "スレッド reveal を引き継ぐ")
  }

  /// 同一ブランチ上で個別 diff 表示中にキャッシュ済みの別 PR へ切り替わった自動表示でも、左列で「概要」の行が選ばれる。
  func testSwitchingToCachedPullRequestSelectsOverviewRowAutomatically() throws {
    let env = try makeTwoPullRequestHost()
    defer { env.cleanup() }
    let pane = env.pane
    env.tab.group.editor.selectScreen(.pullRequest)
    pane.layoutSubtreeIfNeeded()
    pumpMain(
      until: { pane.pullRequest.state?.content?.number == 1 && pane.diffList != nil },
      "前提: PR #1 の概要一覧が出る")

    pane.pullRequest.click(.file("first.swift"))
    pumpMain(until: { pane.diff?.id.path == "first.swift" }, "前提: PR #1 の個別 diff を開いている")

    env.switchActive(2)
    pane.pullRequest.pullRequest.reload()
    pumpMain(
      until: {
        if case .pullRequestOverview(let state)? = pane.shownDiffList {
          return state === env.pr2
        }
        return false
      }, "キャッシュ済み PR #2 の概要一覧へ自動で切り替わる")
    XCTAssertEqual(pane.pullRequest.selection, .overview, "自動表示された PR #2 でも左列が概要を選ぶ")
  }

  /// PR #1 とキャッシュ済み PR #2 を切り替えられるテスト用ホストを作る。
  private func makeTwoPullRequestHost() throws -> TwoPullRequestHost {
    let repo = try TempGitRepo()
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    let head = repo.head()
    let root = GitWorktreeRoot.root(of: repo.root)
    let gitHub1 = PullRequestFakeGitHub()
    let gitHub2 = PullRequestFakeGitHub()
    let makeContent: (Int, [String]) -> GitHubPullRequestContent = { number, paths in
      GitHubPullRequestContent(
        nodeID: "PR_\(number)", number: number, title: "PR #\(number)",
        url: "https://github.com/o/r/pull/\(number)", isDraft: false, state: .open, body: "",
        author: "mio", baseRefName: "main", headRefName: "feat", baseCommit: head,
        headCommit: head, commitCount: 1, commits: [],
        files: paths.map { .init(path: $0, change: .modified, isViewed: false) })
    }
    gitHub1.content = .success(makeContent(1, ["first.swift"]))
    gitHub2.content = .success(makeContent(2, ["second.swift"]))

    let box = ActiveNumberBox(number: 1)
    let source = makeSwitchableSource(box: box, gitHub1: gitHub1, gitHub2: gitHub2)
    let pr2 = try cachePullRequest(number: 2, root: root, source: source)
    _ = BranchPullRequest.shared(for: root, source: source)
    let tab = TerminalTab.alone(cwd: root, editorSurfaces: EditorSurfaces(queriesRoot: nil))
    let pane = tab.group.view.editor
    pane.configure(
      translucency: ChromeTranslucency(), localization: LocalizationStore(language: .ja),
      fontResolver: ChromeFontResolver(), sidebar: EditorSidebarState())
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 500), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.contentView = pane
    return TwoPullRequestHost(
      repo: repo, tab: tab, pane: pane, window: window, gitHub1: gitHub1, pr2: pr2,
      makeContent: makeContent, switchActive: { box.number = $0 })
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

@MainActor private struct TwoPullRequestHost {
  let repo: TempGitRepo
  let tab: TerminalTab
  let pane: EditorPaneView
  let window: NSWindow
  let gitHub1: PullRequestFakeGitHub
  let pr2: PullRequestState
  let makeContent: (Int, [String]) -> GitHubPullRequestContent
  let switchActive: (Int) -> Void

  func cleanup() {
    window.contentView = nil
    tab.group.editor.closeDiff(on: .pullRequest)
    pane.pullRequest.isShown = false
    pane.pullRequest.isTracking = false
  }
}
