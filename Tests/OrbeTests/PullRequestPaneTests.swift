import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class PullRequestPaneTests: OrbeTestCase {
  struct Hosted {
    let tab: WorkspaceTab
    let pane: EditorPaneView
    let window: NSWindow
    var list: NSView { pane.pullRequestList.list }
  }

  final class FakeGitHub {
    var open = true
    var reviewWrites: [GitHubReviewWrite] = []
    var head = "h"
    var number = 9
    var contentFails = false
    var state = GitHubPullRequestState.open
    var holdsLookups = false
    var holdsContents = false
    var files = ["src/a.swift", "b.swift"]
    private(set) var held: [() -> Void] = []
    private let me = GitHubRepoName(nameWithOwner: "me/r")

    var source: PullRequestSource {
      let ref = GitHubBranchRef(repo: me, branch: "feat")
      let content = { [unowned self] (number: Int) in
        GitHubPullRequestContent(
          nodeID: "PR_\(number)", number: number, title: "題",
          url: "https://github.com/me/r/pull/\(number)", isDraft: false, state: state, body: "",
          author: "me", baseRefName: "main", headRefName: "feat", baseCommit: head,
          headCommit: head, commitCount: 0, commits: [],
          files: files.map {
            .init(path: $0, change: .modified, isViewed: false)
          })
      }
      return PullRequestSource(
        branchPullRequests: { [unowned self] _, branch, completion in
          let answer = { [unowned self] in
            let pullRequest = GitHubBranchPR(
              number: number, headRefName: "feat", state: "OPEN", baseRefName: "main",
              headRepository: me, url: "https://github.com/me/r/pull/\(number)")
            completion(
              GitHubBranchPullRequests(
                ledger: nil,
                branches: [
                  branch: .gitHub(ref, pullRequests: .success(open ? [pullRequest] : []))
                ]))
          }
          if holdsLookups { held.append(answer) } else { answer() }
        },
        branchExists: { _, completion in completion(.success(true)) },
        content: { [unowned self] id, completion in
          let answer = { [unowned self] in
            completion(contentFails ? .failure(.reason("")) : .success(content(id.number)))
          }
          if holdsContents { held.append(answer) } else { answer() }
        },
        setViewed: { _, _, _, _ in },
        review: { [unowned self] _, completion in
          completion(
            .success(
              GitHubPullRequestReview(
                viewerIsAuthor: false, headCommit: head, pendingReview: nil,
                threads: [])))
        },
        writeReview: { [unowned self] write, _, pending, _, completion in
          reviewWrites.append(write)
          completion(GitHubReviewWriteResult(pendingReview: pending, failure: nil))
        }, reply: { _, _, _, _, _ in }, results: { _, _ in })
    }

    func release() {
      let answers = held
      held = []
      for answer in answers { answer() }
    }
  }

  var gitHub: FakeGitHub!

  override func setUpWithError() throws {
    gitHub = FakeGitHub()
  }

  func registeredRoot() throws -> String {
    let repo = try TempGitRepo()
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    gitHub.head = repo.head()
    let root = GitWorktreeRoot.root(of: repo.root)
    _ = BranchPullRequest.shared(for: root, source: gitHub.source)
    return root
  }

  func host(_ root: String) -> Hosted {
    let tab = WorkspaceTab.alone(cwd: root, editorSurfaces: EditorSurfaces(queriesRoot: nil))
    tab.group.editor.selectScreen(.files)
    let pane = tab.group.view.editor
    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 400), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.contentView = pane
    pane.layoutSubtreeIfNeeded()
    holdUntilTestEnds(window)
    addTeardownBlock { MainActor.assumeIsolated { pane.switchScreen(.files) } }
    window.makeFirstResponder(pane.focusTarget)
    return Hosted(tab: tab, pane: pane, window: window)
  }

  func shownWithRows(_ hosted: Hosted) {
    hosted.pane.switchScreen(.pullRequest)
    pumpMain(until: { !hosted.pane.pullRequest.layout.items.isEmpty }, "前提: 列に行が出る")
    pumpMain(until: { hosted.list.window != nil }, "前提: 列が窓に載る")
  }

  func testTheRailFocusesTheListOnlyWhenThereAreRows() throws {
    let root = try registeredRoot()
    shownWithRows(host(root))

    let other = host(root)
    other.pane.switchScreen(.pullRequest)
    XCTAssertTrue(
      other.pane.pullRequest.focusRequest,
      "行が在れば、その場で列への焦点を求める。"
        + "これが待たずに成り立たなくなれば、testAFocusRequestForRowsThatGoAwayIsNotLeftBehind の確かめる時点も成り立たない")
    pumpMain(until: { other.window.firstResponder === other.list }, "新しい面でも列に焦点")

    gitHub.open = false
    let empty = host(try registeredRoot())
    empty.pane.switchScreen(.pullRequest)
    XCTAssertFalse(empty.pane.pullRequest.focusRequest, "行が無ければ求めない")
  }

  func testAFocusRequestForRowsThatGoAwayIsNotLeftBehind() throws {
    let hosted = host(try registeredRoot())
    shownWithRows(hosted)
    hosted.pane.switchScreen(.files)
    pumpMain(until: { hosted.window.firstResponder === hosted.pane.focusTarget }, "前提: 本文")

    gitHub.open = false
    hosted.pane.pullRequest.refresh()
    pumpMain(until: { hosted.pane.pullRequest.layout.items.isEmpty }, "PR が無いと分かる")
    hosted.pane.switchScreen(.pullRequest)
    XCTAssertFalse(hosted.pane.pullRequest.focusRequest, "当てる列の無い要求は捨てる")
    XCTAssertTrue(hosted.window.firstResponder === hosted.pane.focusTarget, "本文のまま")

    gitHub.open = true
    hosted.pane.pullRequest.refresh()
    pumpMain(until: { hosted.list.window != nil }, "PR が現れる")
    XCTAssertFalse(hosted.pane.pullRequest.focusRequest, "現れた列への焦点の要求は無い")
    XCTAssertTrue(hosted.window.firstResponder === hosted.pane.focusTarget, "現れても焦点を奪わない")
  }

  private enum Area: CaseIterable {
    case list
    case filterField
    case reviewField
  }

  private func focus(_ area: Area, in hosted: Hosted) throws {
    switch area {
    case .list: hosted.window.makeFirstResponder(hosted.list)
    case .filterField: hosted.window.makeFirstResponder(try filterField(hosted))
    case .reviewField: _ = try openReview(hosted)
    }
  }

  func testTheFocusInThePanelReturnsToTheBodyWhenThePanelGoesAwayOrHides() throws {
    for area in Area.allCases {
      gitHub.open = true
      let hosted = host(try registeredRoot())
      shownWithRows(hosted)
      try focus(area, in: hosted)

      gitHub.open = false
      hosted.pane.pullRequest.refresh()
      pumpMain(
        until: { hosted.window.firstResponder === hosted.pane.focusTarget },
        "\(area) にあった焦点は、PR が消えたら本文へ")

      gitHub.open = true
      hosted.pane.pullRequest.refresh()
      pumpMain(until: { hosted.list.window != nil }, "前提: PR が戻る")
      try focus(area, in: hosted)
      hosted.pane.switchScreen(.files)
      pumpMain(
        until: { hosted.window.firstResponder === hosted.pane.focusTarget },
        "\(area) にあった焦点は、隠したら本文へ")
    }
  }

  func testChangingTheRootStopsWatchingThePreviousPullRequest() throws {
    for area in Area.allCases {
      let hosted = host(try registeredRoot())
      shownWithRows(hosted)
      let previous = try XCTUnwrap(hosted.pane.pullRequest.state)
      try focus(area, in: hosted)

      let next = try registeredRoot()
      hosted.tab.group.rekey(next)
      XCTAssertFalse(previous.isWatched, "前の根の PR を見るのをやめる")
      pumpMain(until: { hosted.pane.pullRequest.state != nil }, "新しい根の PR を見る")
      XCTAssertEqual(hosted.pane.pullRequest.root, next)
      XCTAssertTrue(try XCTUnwrap(hosted.pane.pullRequest.state).isWatched)
      XCTAssertFalse(hosted.pane.pullRequest.focusRequest, "\(area): 新しい根のパネルは焦点を求めない")
      XCTAssertTrue(
        hosted.window.firstResponder === hosted.pane.focusTarget, "\(area) にあった焦点は本文へ")
    }
  }

  func testSwitchingTheLanguageRereadsTheVisibleRows() throws {
    let hosted = host(try registeredRoot())
    shownWithRows(hosted)
    let header = { (language: Language) in L10n.string(.editorPrOverview, language) }
    let labels = { self.rowViews(in: hosted.list).compactMap { $0.accessibilityLabel() } }
    let before = hosted.pane.localization.language
    let after: Language = before == .ja ? .en : .ja
    pumpMain(until: { labels().contains(header(before)) }, "前提: 「概要」の行が見えている")

    hosted.pane.localization.language = after
    pumpMain(until: { labels().contains(header(after)) }, "切り替えた言語で読み直す")
  }

  private func rowViews(in view: NSView) -> [PrRowView] {
    view.subviews.flatMap { ($0 as? PrRowView).map { [$0] } ?? rowViews(in: $0) }
  }

  func testTheFilesViewChosenElsewhereRebuildsTheRows() throws {
    let hosted = host(try registeredRoot())
    shownWithRows(hosted)
    XCTAssertNotNil(hosted.pane.pullRequest.layout.index[.folder("src")], "前提: ツリー")

    hosted.pane.sidebar.setPullRequestFilesAsTree(false)
    pumpMain(
      until: { hosted.pane.pullRequest.layout.index[.folder("src")] == nil }, "リストに組み直す")
    hosted.pane.sidebar.setPullRequestFilesAsTree(true)
    pumpMain(
      until: { hosted.pane.pullRequest.layout.index[.folder("src")] != nil }, "ツリーに組み直す")
  }

  private func reviewField(_ hosted: Hosted) throws -> MessageTextView {
    shownWithRows(hosted)
    return try openReview(hosted)
  }

  func openReview(_ hosted: Hosted) throws -> MessageTextView {
    let review = hosted.pane.reviewPopup
    pumpMain(
      until: { review.canOpen && hosted.pane.pullRequest.state?.diffEnds != nil },
      "前提: レビューを開けて、diff の両端が揃う")
    review.requestOpen()
    pumpMain(
      until: {
        self.messageField(in: hosted.pane.dockHost)
          .map { hosted.window.firstResponder === $0 } ?? false
      }, "前提: 開いたポップアップの欄に焦点")
    return try XCTUnwrap(messageField(in: hosted.pane.dockHost))
  }

  func messageField(in view: NSView) -> MessageTextView? {
    (view as? MessageTextView) ?? view.subviews.lazy.compactMap(messageField(in:)).first
  }

  func testCommandReturnInTheReviewFieldSendsTheVisibleText() throws {
    let hosted = host(try registeredRoot())
    let field = try reviewField(hosted)
    field.insertText("見ました", replacementRange: NSRange(location: NSNotFound, length: 0))
    field.keyDown(with: .key("\r", []))
    XCTAssertEqual(field.string, "見ました\n", "↵ は改行")
    field.setMarkedText(
      "かくにん", selectedRange: NSRange(location: 4, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertTrue(gitHub.reviewWrites.isEmpty, "前提: まだ送っていない")

    XCTAssertTrue(hosted.pane.performKeyEquivalent(with: .key("\r")))
    XCTAssertEqual(gitHub.reviewWrites, [.submit(.comment, body: "見ました\nかくにん")])
    let review = hosted.pane.reviewPopup
    let state = try XCTUnwrap(hosted.pane.pullRequest.state)
    pumpMain(
      until: { !review.isOpen && state.reviewDraft.body.isEmpty }, "通ればポップアップが閉じ、書きかけが空になる")
  }

  func testOnlyAComposingTextMakesTheReviewSubmittable() throws {
    let hosted = host(try registeredRoot())
    let field = try reviewField(hosted)
    let panel = hosted.pane.pullRequest
    let review = hosted.pane.reviewPopup
    let compose = { (text: String) in
      field.setMarkedText(
        text, selectedRange: NSRange(location: text.utf16.count, length: 0),
        replacementRange: NSRange(location: NSNotFound, length: 0))
    }
    XCTAssertFalse(review.canSubmit, "前提: 空の欄")

    compose("けんとう")
    XCTAssertTrue(review.canSubmit)
    compose("")
    XCTAssertFalse(review.canSubmit, "変換を取り消した")

    compose("けんとう")
    field.insertText("検討", replacementRange: NSRange(location: NSNotFound, length: 0))
    pumpMain(until: { panel.state?.reviewDraft.body == "検討" }, "IME の確定が書きかけへ入る")
    panel.state?.reviewDraft.body = ""
    XCTAssertFalse(review.canSubmit, "確定した後は、終わった変換の字のせいで送れる姿のままになることはない")
  }

  func testSwitchingThePullRequestWhileComposingLeavesTheTextWithThePreviousOne() throws {
    let hosted = host(try registeredRoot())
    let field = try reviewField(hosted)
    let panel = hosted.pane.pullRequest
    let previous = try XCTUnwrap(panel.state)
    field.insertText("前の", replacementRange: NSRange(location: NSNotFound, length: 0))
    field.setMarkedText(
      "かきかけ", selectedRange: NSRange(location: 4, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))

    gitHub.number = 10
    panel.refresh()
    pumpMain(
      until: { panel.state.map { $0 !== previous && $0.review != nil } ?? false }, "次の PR を見る")
    XCTAssertEqual(previous.reviewDraft.body, "前のかきかけ")
    XCTAssertEqual(panel.state?.reviewDraft.body, "")
    XCTAssertFalse(hosted.pane.reviewPopup.isOpen, "前の PR のポップアップは閉じる")
    XCTAssertEqual(hosted.pane.reviewPopup.composition, "")
    pumpMain(
      until: { hosted.window.firstResponder === hosted.list }, "焦点は開く前に在った一覧へ戻る")
  }

  func testCommandReturnSendsOnlyOnceAndOnlyFromTheReviewField() throws {
    let hosted = host(try registeredRoot())
    let field = try reviewField(hosted)
    XCTAssertTrue(hosted.pane.performKeyEquivalent(with: .key("\r")), "空の欄では送れず、食う")
    field.insertText("見ました", replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertTrue(hosted.pane.performKeyEquivalent(with: .key("\r", isRepeat: true)))
    XCTAssertTrue(gitHub.reviewWrites.isEmpty, "送れない間と繰り返しは送らない")

    hosted.window.makeFirstResponder(hosted.list)
    XCTAssertFalse(hosted.pane.performKeyEquivalent(with: .key("\r")))
    XCTAssertTrue(gitHub.reviewWrites.isEmpty, "欄の外の ⌘↵ は送らない")
  }
}
