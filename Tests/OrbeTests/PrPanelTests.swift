import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class PrPanelTests: OrbeTestCase {
  var repo: TempGitRepo!
  var panel: PrPanel!
  private var writes: [(viewed: Bool, paths: Set<String>)] = []
  private var opened: [(key: EditorDiff.Key, opening: ScmPanel.Opening)] = []
  var overviews = 0
  private let me = GitHubRepoName(nameWithOwner: "me/r")
  private var files = ["src/a/x.swift", "src/a/y.swift", "src/b.swift", "README.md"]
  private var asTree = true
  var open = true
  var number = 9
  var viewerIsAuthor = false
  var pendingComments = 0
  var threads: [GitHubPullRequestReview.Thread] = []
  var reviewWrites: [GitHubReviewWrite] = []
  var reviewFailure: GitHubFailure?
  var holdsReviewWrites = false
  var heldReviewWrites: [() -> Void] = []
  var readFailure: GitHubFailure?
  var reviewReadFailure: GitHubFailure?
  var resultsReadFailure: GitHubFailure?
  var viewedFailure: GitHubFailure?
  var renamed: Set<String> = []
  var holdsContents = false
  var heldContents: [() -> Void] = []
  var head = ""
  var reviewHead = ""

  override func setUpWithError() throws {
    repo = try TempGitRepo()
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    head = repo.head()
    reviewHead = head
    writes = []
    opened = []
    overviews = 0
    asTree = true
    open = true
    panel = PrPanel(root: repo.root, source: source)
    panel.filesAsTree = { [unowned self] in asTree }
    panel.onViewAsTree = { [unowned self] in asTree = $0 }
    panel.navigation.delay.schedule = { _, fire in fire() }
    panel.onOpenDiff = { [unowned self] key, opening in opened.append((key, opening)) }
    panel.onShowOverview = { [unowned self] in overviews += 1 }
  }

  override func tearDown() {
    hide(panel)
    super.tearDown()
  }

  func show(_ panel: PrPanel) {
    panel.isTracking = true
    panel.isShown = true
  }

  func hide(_ panel: PrPanel) {
    panel.isShown = false
    panel.isTracking = false
  }

  var source: PullRequestSource {
    let ref = GitHubBranchRef(repo: me, branch: "feat")
    return PullRequestSource(
      branchPullRequests: { [unowned self] _, branch, completion in
        let pullRequest = GitHubBranchPR(
          number: number, headRefName: "feat", state: "OPEN", baseRefName: "main",
          headRepository: me, url: "https://github.com/me/r/pull/\(number)")
        let found: Result<[GitHubBranchPR], GitHubFailure> =
          readFailure.map { .failure($0) } ?? .success(open ? [pullRequest] : [])
        completion(
          GitHubBranchPullRequests(
            ledger: nil, branches: [branch: .gitHub(ref, pullRequests: found)]))
      },
      branchExists: { _, completion in completion(.success(true)) },
      content: { [unowned self] _, completion in
        let answer = { [unowned self] in
          completion(readFailure.map { .failure($0) } ?? .success(content))
        }
        if holdsContents { heldContents.append(answer) } else { answer() }
      },
      setViewed: { [unowned self] viewed, paths, _, completion in
        writes.append((viewed, paths))
        completion(
          GitHubViewedWrite(written: viewedFailure == nil ? paths : [], failure: viewedFailure))
      },
      review: { [unowned self] _, completion in
        completion(
          (readFailure ?? reviewReadFailure).map { .failure($0) }
            ?? .success(
              GitHubPullRequestReview(
                viewerIsAuthor: viewerIsAuthor, headCommit: reviewHead,
                pendingReview: pendingComments > 0
                  ? .init(id: "R", commentCount: pendingComments) : nil, threads: threads)))
      },
      writeReview: { [unowned self] write, _, pending, _, completion in
        reviewWrites.append(write)
        let answer = { [unowned self] in
          completion(GitHubReviewWriteResult(pendingReview: pending, failure: reviewFailure))
        }
        if holdsReviewWrites { heldReviewWrites.append(answer) } else { answer() }
      },
      reply: { _, _, _, _, _ in },
      results: { [unowned self] _, completion in
        if let resultsReadFailure { completion(.failure(resultsReadFailure)) }
      })
  }

  private var content: GitHubPullRequestContent {
    GitHubPullRequestContent(
      nodeID: "PR_1", number: number, title: "題", url: "https://github.com/me/r/pull/\(number)",
      isDraft: false, state: .open, body: "", author: "me", baseRefName: "main",
      headRefName: "feat",
      baseCommit: head, headCommit: head, commitCount: 2,
      commits: [.init(oid: "c1", headline: "一"), .init(oid: "c2", headline: "二")],
      files: files.map {
        .init(
          path: $0, change: renamed.contains($0) ? .renamed : .modified,
          isViewed: $0 == "src/a/x.swift")
      })
  }

  private func reload(files next: [String]) {
    files = next
    panel.refresh()
    pumpMain(
      until: {
        self.panel.layout.items.count(where: { if case .file = $0 { true } else { false } })
          == next.count
      },
      "前提: 読み直した中身で行を組み直す")
  }

  func reviewed() throws -> PullRequestState {
    let state = try shown()
    pumpMain(until: { state.review != nil && state.diffEnds != nil }, "前提: レビューのやりとりと diff の両端が届く")
    return state
  }

  func shown() throws -> PullRequestState {
    show(panel)
    pumpMain(until: { self.panel.state?.content != nil }, "前提: PR の中身が届く")
    return try XCTUnwrap(panel.state)
  }

  func row(_ id: PrRowID) throws -> Int {
    try XCTUnwrap(panel.layout.index[id], "\(id) の行")
  }

  func testShowingThePanelWatchesThePullRequestAndHidingStops() throws {
    XCTAssertNil(panel.state, "出す前は PR を引かない")
    let state = try shown()
    XCTAssertTrue(state.isWatched)

    hide(panel)
    XCTAssertFalse(state.isWatched, "隠せば PR の状態を見るのをやめる")
  }

  func testDownCrossesTheRowsAndPreviewsTheFilesItReaches() throws {
    let state = try shown()
    panel.select(nil)
    var visited: [PrRowID?] = []
    for _ in 0..<8 {
      panel.moveSelection(by: 1, isRepeat: false, in: panel.layout)
      visited.append(panel.selection)
    }
    XCTAssertEqual(
      visited,
      [
        .overview, .folder("src"), .folder("src/a"), .file("src/a/x.swift"),
        .file("src/a/y.swift"), .file("src/b.swift"), .file("README.md"), .file("README.md"),
      ])
    XCTAssertEqual(
      opened.map(\.key.path), ["src/a/x.swift", "src/a/y.swift", "src/b.swift", "README.md"],
      "フォルダでは開かない")
    XCTAssertTrue(opened.allSatisfy { $0.key.kind == .pullRequest(state) && $0.opening == .browse })
    XCTAssertEqual(overviews, 1, "「概要」の行へ動くと概要を出す")
  }

  func testLeftAndRightWalkUpAndDownTheTree() throws {
    _ = try shown()
    panel.select(.file("src/a/y.swift"))
    var walked: [PrRowID?] = []
    for _ in 0..<5 {
      panel.moveLeft(in: panel.layout)
      walked.append(panel.selection)
    }
    XCTAssertEqual(
      walked,
      [.folder("src/a"), .folder("src/a"), .folder("src"), .folder("src"), .folder("src")])
    XCTAssertEqual(panel.closedFolders, ["src", "src/a"], "開いたフォルダは ← で畳む")

    walked = []
    for _ in 0..<4 {
      panel.moveRight(isRepeat: false, in: panel.layout)
      walked.append(panel.selection)
    }
    XCTAssertEqual(
      walked, [.folder("src"), .folder("src/a"), .folder("src/a"), .file("src/a/x.swift")])
    XCTAssertEqual(panel.closedFolders, [], "畳んだフォルダは → で開く")
    XCTAssertEqual(opened.map(\.key.path), ["src/a/x.swift"], "ファイルへ動いたときだけ開く")
  }

  func testEnterOpensAFileForGoodAndTogglesFolders() throws {
    _ = try shown()
    let list = PrListSource(panel: panel)
    let enter = RowListKey(action: .enter, isRepeat: false)

    panel.select(.file("README.md"))
    list.perform(enter, in: panel.layout)
    XCTAssertEqual(opened.map(\.key.path), ["README.md"])
    XCTAssertEqual(opened.last?.opening, .commit, "普通の文書")

    panel.select(.folder("src"))
    list.perform(enter, in: panel.layout)
    XCTAssertEqual(panel.closedFolders, ["src"], "フォルダは畳む")
    XCTAssertEqual(opened.count, 1, "フォルダでは開かない")

    panel.select(.overview)
    list.perform(enter, in: panel.layout)
    XCTAssertEqual(overviews, 1)
  }

  func testHoldingDownOpensOnlyTheFirstAndTheLastFile() throws {
    _ = try shown()
    let list = PrListSource(panel: panel)
    panel.select(.folder("src/a"))

    list.perform(RowListKey(action: .down, isRepeat: false), in: panel.layout)
    XCTAssertEqual(opened.map(\.key.path), ["src/a/x.swift"], "押し始めはすぐ開く")
    list.perform(RowListKey(action: .down, isRepeat: true), in: panel.layout)
    XCTAssertEqual(panel.selection, .file("src/a/y.swift"))
    XCTAssertEqual(opened.count, 1, "押している間は開かない")
    list.keyDidRelease()
    XCTAssertEqual(opened.map(\.key.path), ["src/a/x.swift", "src/a/y.swift"], "離したら最後の行")
    XCTAssertEqual(opened.last?.opening, .browse)
  }

  func testAPendingOpenIsDroppedWhenAttentionLeavesTheList() throws {
    _ = try shown()
    let list = PrListSource(panel: panel)
    let enter = RowListKey(action: .enter, isRepeat: false)
    let leaves: [(String, () -> Void)] = [
      ("列から焦点が外れた", { list.focusDidChange(false) }),
      ("Enter", { list.perform(enter, in: self.panel.layout) }),
      ("パネルが隠れた", { self.panel.isShown = false }),
    ]
    for (name, leave) in leaves {
      panel.select(.file("src/b.swift"))
      list.perform(RowListKey(action: .up, isRepeat: true), in: panel.layout)
      XCTAssertEqual(panel.selection, .file("src/a/y.swift"), name)
      leave()
      let count = opened.count
      list.keyDidRelease()
      XCTAssertEqual(opened.count, count, "\(name): 待っていた開きは走らない")
    }
  }

  func testCollapsingMovesAHiddenSelectionToTheCollapsedRow() throws {
    _ = try shown()
    panel.select(.file("src/a/x.swift"))
    panel.toggleFolder(at: try row(.folder("src")), in: panel.layout)
    XCTAssertEqual(panel.selection, .folder("src"), "下のファイル")
    panel.toggleFolder(at: try row(.folder("src")), in: panel.layout)

    panel.select(.folder("src/a"))
    panel.toggleFolder(at: try row(.folder("src")), in: panel.layout)
    XCTAssertEqual(panel.selection, .folder("src"), "下のフォルダ")
  }

  func testARowThatLeavesThePullRequestHandsTheSelectionToTheRowInItsPlace() throws {
    _ = try shown()
    panel.select(.file("src/a/y.swift"))
    reload(files: ["src/a/x.swift", "src/b.swift", "README.md"])
    XCTAssertEqual(panel.selection, .file("src/b.swift"), "同じ位置の行")

    panel.select(.file("README.md"))
    reload(files: ["src/b.swift"])
    XCTAssertEqual(panel.selection, .file("src/b.swift"), "同じ位置に行が無ければ最後の行")

    reload(files: [])
    XCTAssertNil(panel.selection, "変更ファイルの行が無ければ外す")
    XCTAssertTrue(opened.isEmpty, "選び直しでは開かない")
  }

  func testAFocusRequestIsDroppedWhenTheRowsGoAway() throws {
    _ = try shown()
    var closings = 0
    panel.onFocusWillClose = { closings += 1 }
    panel.requestFocus()

    open = false
    panel.refresh()
    pumpMain(until: { self.panel.layout.items.isEmpty }, "PR が無いと分かる")
    XCTAssertFalse(panel.focusRequest, "当てる列の無い要求は捨てる")
    XCTAssertEqual(closings, 1, "列が消える前に 1 回知らせる")
  }

  func testSwitchingToTheListRebuildsTheRowsAtOnce() throws {
    _ = try shown()
    panel.select(.folder("src/a"))
    panel.toggleViewAsTree()
    XCTAssertFalse(asTree, "アプリ全体の選択へ書く")
    XCTAssertNil(panel.layout.index[.folder("src")], "リストにはフォルダの行が無い")
    XCTAssertEqual(panel.selection, .file("src/a/x.swift"), "配下の最初のファイル")

    panel.toggleViewAsTree()
    XCTAssertNotNil(panel.layout.index[.folder("src")], "ツリーに戻す")
    XCTAssertEqual(panel.selection, .file("src/a/x.swift"), "ファイルの選択はそのまま")
  }

  func testTheFolderCheckSetsAllUnlessAllAreViewedThenClearsAll() throws {
    let state = try shown()
    let src = ["src/a/x.swift", "src/a/y.swift", "src/b.swift"]

    panel.press(try row(.folder("src")), .viewed, in: panel.layout)
    XCTAssertTrue(src.allSatisfy(state.isViewed), "一部だけなら全部付ける")
    XCTAssertEqual(writes.map(\.viewed), [true])
    XCTAssertEqual(writes.last?.paths, ["src/a/y.swift", "src/b.swift"], "付いていないものだけ書く")

    panel.press(try row(.folder("src")), .viewed, in: panel.layout)
    XCTAssertFalse(src.contains(where: state.isViewed), "全部確認済みなら全部外す")
    XCTAssertEqual(writes.last?.viewed, false)
    XCTAssertEqual(writes.last?.paths, Set(src))
  }
}
