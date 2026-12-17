import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// PR のコミットタブの結合検証——初回先頭コミット自動展開、複数展開・再クリック畳み・個別⇔一覧往復、
/// マージ注記・空コミット・未 push 札なし。タブ往復・`v`/`c`・レビューポップアップ・⌘P は `+Navigation`、
/// タブ切替の焦点退避・間引き破棄は `+Focus`、詳細の共有・タブ復帰の同期・`bounds` 回復は `+Recovery`、
/// PR 切替・force-push・未 fetch 回復は `+Edges`、列から押し出されたコミットと範囲外のコミットは `+Removal`。
@MainActor
final class PullRequestCommitsPaneTests: OrbeTestCase {
  @MainActor
  struct Hosted {
    let tab: WorkspaceTab
    let pane: EditorPaneView
    let window: NSWindow
    var panel: PrPanel { pane.pullRequest }
    var filesList: NSView { pane.pullRequestList.list }
    var commitList: NSView { pane.pullRequestCommitList.list }
  }

  final class FakeGitHub {
    var open = true
    var number = 21
    var base = ""
    var head = ""
    var files: [String] = []
    var commits: [GitHubPullRequestContent.Commit] = []
    var commitCount: Int?
    var contentFails = false
    var holdsLookups = false
    var holdsContents = false
    private(set) var held: [() -> Void] = []
    private let me = GitHubRepoName(nameWithOwner: "me/r")

    var source: PullRequestSource {
      let ref = GitHubBranchRef(repo: me, branch: "feat")
      return PullRequestSource(
        branchPullRequests: { [unowned self] _, branch, completion in
          let answer = { [unowned self] in
            let pr = GitHubBranchPR(
              number: number, headRefName: "feat", state: "OPEN", baseRefName: "main",
              headRepository: me, url: "https://github.com/me/r/pull/\(number)")
            completion(
              GitHubBranchPullRequests(
                ledger: GitHubRemoteLedger.Resolved(repositories: ["origin": .github(me)]),
                branches: [branch: .gitHub(ref, pullRequests: .success(open ? [pr] : []))]))
          }
          if holdsLookups { held.append(answer) } else { answer() }
        },
        branchExists: { _, completion in completion(.success(true)) },
        content: { [unowned self] id, completion in
          let answer = { [unowned self] in
            if contentFails {
              completion(.failure(.reason("read failed")))
              return
            }
            completion(
              .success(
                GitHubPullRequestContent(
                  nodeID: "PR_\(id.number)", number: id.number, title: "PR #\(id.number)",
                  url: "https://github.com/me/r/pull/\(id.number)", isDraft: false, state: .open,
                  body: "", author: "me", baseRefName: "main", headRefName: "feat",
                  baseCommit: base, headCommit: head, commitCount: commitCount ?? commits.count,
                  commits: commits,
                  files: files.map { .init(path: $0, change: .modified, isViewed: false) })))
          }
          if holdsContents { held.append(answer) } else { answer() }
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

    func release() {
      let pending = held
      held = []
      for item in pending { item() }
    }
  }

  var gitHub: FakeGitHub!

  override func setUpWithError() throws {
    gitHub = FakeGitHub()
  }

  func commitFile(
    _ repo: TempGitRepo, path: String, content: String, message: String
  ) throws -> String {
    try repo.write(path, content)
    XCTAssertTrue(repo.git(["add", path]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", message]).isSuccess)
    return repo.head()
  }

  func host(_ repo: TempGitRepo) -> Hosted {
    host(root: repo.root)
  }

  func host(root path: String) -> Hosted {
    let root = GitWorktreeRoot.root(of: path)
    _ = BranchPullRequest.shared(for: root, source: gitHub.source)
    let tab = WorkspaceTab.alone(cwd: root, editorSurfaces: EditorSurfaces(queriesRoot: nil))
    tab.group.editor.selectScreen(.files)
    let pane = tab.group.view.editor
    var settings = SettingsLayer()
    settings[SettingKeys.scmAutoFetch] = false
    pane.settings = { EffectiveSettings(settings) }
    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 1000, height: 500), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.contentView = pane
    pane.layoutSubtreeIfNeeded()
    holdUntilTestEnds(window)
    addTeardownBlock { MainActor.assumeIsolated { pane.switchScreen(.files) } }
    pane.switchScreen(.pullRequest)
    pumpMain(until: { !pane.pullRequest.layout.items.isEmpty }, "前提: PR の行が揃う")
    return Hosted(tab: tab, pane: pane, window: window)
  }

  func allTexts(in picture: ZonePicture) -> [String] {
    picture.layers.flatMap { $0.layer.elements }.compactMap { element in
      if case .text(let line) = element { line.runs.map(\.string).joined() } else { nil }
    }
  }

  func overviewControls(in picture: ZonePicture) -> [CommitOverviewControl] {
    picture.layers.flatMap { $0.layer.elements }.compactMap { element in
      if case .button(let button) = element {
        button.id.base as? CommitOverviewControl
      } else {
        nil
      }
    }
  }

  /// 初回コミットタブ表示で古い順の先頭コミットが自動展開・表示され（未 push 札なし）、
  /// マージコミットの 1 つ目の親注記・複数展開・空コミットの空カードが正しく出る。
  func testCommitsTabAutoOpensFirstMultiExpandsAndRendersMergeAndEmpty() throws {
    let repo = try TempGitRepo()
    let base = repo.head()
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    let c1 = try commitFile(repo, path: "first.txt", content: "f1\n", message: "first pr commit")
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "side", base]).isSuccess)
    _ = try commitFile(repo, path: "side.txt", content: "side\n", message: "side commit")
    XCTAssertTrue(repo.git(["switch", "-q", "feat"]).isSuccess)
    XCTAssertTrue(repo.git(["merge", "--no-ff", "-qm", "merge side", "side"]).isSuccess)
    let mergeOid = repo.head()
    XCTAssertTrue(repo.git(["commit", "--allow-empty", "-qm", "empty pr commit"]).isSuccess)
    let emptyOid = repo.head()

    gitHub.base = base
    gitHub.head = emptyOid
    gitHub.files = ["first.txt", "side.txt"]
    gitHub.commits = [
      .init(oid: c1, headline: "first pr commit", author: "alice", isMerge: false),
      .init(oid: mergeOid, headline: "merge side", author: "alice", isMerge: true),
      .init(oid: emptyOid, headline: "empty pr commit", author: "alice", isMerge: false),
    ]

    let hosted = host(repo)
    let state = try XCTUnwrap(hosted.panel.state)
    let tree = hosted.panel.commitTree
    let lang = hosted.pane.localization.language

    hosted.panel.onSelectTab(.commits)
    pumpMain(
      until: {
        hosted.panel.tab == .commits
          && hosted.tab.group.editor.heldDiffList(in: .pullRequestCommit)?.id
            == .commit(oid: c1, origin: .pullRequest(state))
          && hosted.pane.diffList?.files.map(\.path) == ["first.txt"]
      }, "先頭コミット c1 が自動展開・表示される")
    XCTAssertTrue(tree.expanded.contains(c1))
    XCTAssertEqual(tree.selection, .commit(oid: c1))
    let c1Zone = try XCTUnwrap(hosted.pane.diffList?.lead as? CommitOverviewZone)
    XCTAssertFalse(
      allTexts(in: c1Zone.picture(width: 640)).contains(L10n.string(.editorCommitUnpushed, lang)),
      "PR コミットには未 push 札を出さない")

    let mergeRow = try XCTUnwrap(tree.layout.index[.commit(oid: mergeOid)])
    tree.click(mergeRow, in: tree.layout)
    pumpMain(until: { hosted.pane.diffList?.files.map(\.path) == ["side.txt"] }, "マージ差分表示")
    XCTAssertEqual(tree.expanded, [c1, mergeOid], "複数コミットを同時に展開できる")
    let mergeZone = try XCTUnwrap(hosted.pane.diffList?.lead as? CommitOverviewZone)
    XCTAssertTrue(
      allTexts(in: mergeZone.picture(width: 640)).joined(separator: " ")
        .contains(String(c1.prefix(7))), "マージ注記に 1 つ目の親 SHA を含む")

    let emptyRow = try XCTUnwrap(tree.layout.index[.commit(oid: emptyOid)])
    tree.click(emptyRow, in: tree.layout)
    pumpMain(
      until: { hosted.pane.commitDetails.detail(oid: emptyOid)?.files.isEmpty == true }, "空コミット確定")
    let emptyZone = try XCTUnwrap(hosted.pane.diffList?.lead as? CommitOverviewZone)
    XCTAssertTrue(
      allTexts(in: emptyZone.picture(width: 640)).contains(
        L10n.string(.editorCommitEmptyTitle, lang))
    )
  }

  /// 表示中コミットの再クリックで子行だけ畳み、見出しパス押下で個別差分へ移り、戻りボタン `<sha> 一覧` で
  /// 元の位置・折りたたみを保った一覧へ戻る。
  func testReclickCollapsesAndPathToSingleRoundTripsBackToCommitList() throws {
    let repo = try TempGitRepo()
    let base = repo.head()
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    try repo.write("first.txt", "f1\n")
    try repo.write("second.txt", "s1\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "two files"]).isSuccess)
    let c1 = repo.head()

    gitHub.base = base
    gitHub.head = c1
    gitHub.files = ["first.txt", "second.txt"]
    gitHub.commits = [.init(oid: c1, headline: "two files", author: "alice")]

    let hosted = host(repo)
    let tree = hosted.panel.commitTree
    hosted.panel.onSelectTab(.commits)
    pumpMain(
      until: { hosted.pane.diffList?.files.map(\.path) == ["first.txt", "second.txt"] },
      "2 ファイルのコミット一覧が出る")
    let c1List = try XCTUnwrap(hosted.pane.diffList)

    // 同じコミット行の再クリックで子行を畳み、本体一覧と選択は維持する。
    let c1Row = try XCTUnwrap(tree.layout.index[.commit(oid: c1)])
    tree.click(c1Row, in: tree.layout)
    XCTAssertFalse(tree.expanded.contains(c1))
    XCTAssertTrue(hosted.pane.diffList === c1List)
    XCTAssertEqual(tree.selection, .commit(oid: c1))

    // 区画を畳んでから 2 件目の見出しパスを押すと個別へ移り、親が展開され子ファイルが選ばれる。
    let firstKey = c1List.files[0]
    let secondKey = c1List.files[1]
    c1List.setCollapsed(true, of: firstKey)
    try XCTUnwrap(c1List.header(of: secondKey)).zone(.pressed(DiffHeaderControl.path))
    XCTAssertEqual(hosted.pane.diff?.id, secondKey)
    XCTAssertTrue(tree.expanded.contains(c1))
    XCTAssertEqual(tree.selection, .file(oid: c1, path: "second.txt"))
    let single = try XCTUnwrap(hosted.pane.diffList)
    XCTAssertEqual(
      single.headerValue(secondKey)?.navigation, .back(.commit(String(c1.prefix(7)))))

    // 戻りボタン `<sha> 一覧` で保持一覧へ戻り、折りたたみが保たれる。
    try XCTUnwrap(single.header(of: secondKey)).zone(.pressed(DiffHeaderControl.back))
    XCTAssertNil(hosted.pane.diff)
    XCTAssertTrue(hosted.pane.diffList === c1List)
    XCTAssertTrue(c1List.isCollapsed(firstKey))
    XCTAssertEqual(tree.selection, .commit(oid: c1))
  }
}
