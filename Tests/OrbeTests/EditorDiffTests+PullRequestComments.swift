import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorDiffTests {
  func commentedDiff(
    _ remote: Remote, path: String = "a.txt",
    change: GitHubPullRequestContent.Change = .modified, width: CGFloat = 900,
    edit: (() throws -> Void)? = nil
  ) throws -> (EditorDiff, MetalTextSurface) {
    let opened = try commentedTab(remote, path: path, change: change, width: width, edit: edit)
    return (opened.diff, try engine(opened.diff.newSurface))
  }

  func commentedTab(
    _ remote: Remote, path: String = "a.txt",
    change: GitHubPullRequestContent.Change = .modified, width: CGFloat = 900,
    edit: (() throws -> Void)? = nil
  ) throws -> (diff: EditorDiff, tab: WorkspaceTab) {
    let base = repo.head()
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    try (edit ?? { try self.repo.write("a.txt", "one\ntwo\nTHREE\nfour\n") })()
    XCTAssertTrue(repo.git(["commit", "-qam", "change"]).isSuccess)
    let head = repo.head()
    remote.head = head
    remote.content = GitHubPullRequestContent(
      nodeID: "PR_7", number: 7, title: "題", url: "https://github.com/me/r/pull/7", isDraft: false,
      state: .open, body: "", author: "me", baseRefName: "main", headRefName: "feat",
      baseCommit: base, headCommit: head, commitCount: 1, commits: [],
      files: [.init(path: path, change: change, isViewed: false)])
    let me = GitHubRepoName(nameWithOwner: "me/r")
    let state = PullRequestState.shared(
      for: PullRequestState.Key(
        commonDir: try repo.open().commonDir,
        id: try XCTUnwrap(GitHubItemID(repo: "me/r", number: 7))
      ),
      source: PullRequestSource(
        branchPullRequests: { _, branch, completion in
          let pullRequest = GitHubBranchPR(
            number: 7, headRefName: "feat", state: "OPEN", baseRefName: "main",
            headRepository: me, url: "https://github.com/me/r/pull/7")
          completion(
            GitHubBranchPullRequests(
              ledger: nil,
              branches: [
                branch: .gitHub(
                  GitHubBranchRef(repo: me, branch: branch), pullRequests: .success([pullRequest]))
              ]))
        },
        branchExists: { _, _ in },
        content: { _, completion in
          completion(remote.content.map { .success($0) } ?? .failure(.reason("")))
        },
        setViewed: { _, _, _, _ in },
        review: { _, completion in
          let answer = {
            completion(
              .success(
                GitHubPullRequestReview(
                  viewerIsAuthor: false, headCommit: remote.head,
                  pendingReview: remote.pendingReview, threads: remote.threads)))
          }
          if remote.holdsReviews { remote.heldReviews.append(answer) } else { answer() }
        },
        writeReview: { write, _, pending, _, completion in
          remote.receive(.write(write)) {
            completion(GitHubReviewWriteResult(pendingReview: pending, failure: remote.failure))
          }
        },
        reply: { reply, _, pending, _, completion in
          remote.receive(.reply(reply)) {
            completion(remote.replyResult(naming: pending))
          }
        }, results: { _, _ in }))
    state.attach(repo: try repo.open(), fetchRemote: nil, headRemote: nil)
    _ = BranchPullRequest.shared(for: repo.root, source: state.source)
    return try open(state, path: path, width: width)
  }

  func open(
    _ state: PullRequestState, path: String = "a.txt", width: CGFloat = 900,
    into: WorkspaceTab? = nil
  ) throws -> (diff: EditorDiff, tab: WorkspaceTab) {
    let tab = into ?? tab(width: width).0
    let diff = try tab.group.editor.openDiff(id(path, .pullRequest(state)))
    tab.group.editor.selectScreen(.pullRequest)
    pumpMain(
      until: {
        diff.content == .ready && diff.comments?.isSettled == true && diff.newSurface != nil
          && diff.comments?.isCurrentPullRequest == true
      },
      "PR の diff と印を出せる行が揃い、PR が根の worktree の今の PR と分かる")
    return (diff, tab)
  }

  func testAPullRequestThatIsNoLongerTheWorktreesDoesNotTakeNewComments() throws {
    let remote = Remote()
    let (diff, surface) = try commentedDiff(remote)
    let layer = try XCTUnwrap(diff.comments)
    layer.surface(surface, didMarkFrom: .document(3), to: .document(3))
    let draft = try XCTUnwrap(layer.draft(at: .at(.new, 3)))
    surface.replaceText(of: draft.composer.field, with: "書きかけ")
    XCTAssertTrue(repo.git(["switch", "-q", "main"]).isSuccess)
    pumpMain(until: { !layer.isCurrentPullRequest }, "前提: ブランチを切り替えると今の PR でなくなる")

    draft.zone(.pressed(PrCommentControl.add))
    XCTAssertEqual(remote.writes, [])
    XCTAssertEqual(
      draft.band, PrCommentBand.failure(L10n.string(.editorPrThreadNotCurrent, Self.language)),
      "送れる所を告げる")
    XCTAssertEqual(draft.composer.text, "書きかけ")
  }

  func testAThreadSitsUnderItsLineAndCommentableLinesCarryTheMark() throws {
    let remote = Remote()
    remote.threads = [
      GitHubPullRequestReview.Thread(
        id: "T", path: "a.txt", lines: .at(.new, 3), isResolved: false, canReply: true,
        canResolve: true, canUnresolve: false,
        comments: [
          .init(id: "C", author: "you", body: "本文", createdAt: Date(), isPending: true)
        ])
    ]
    let (diff, surface) = try commentedDiff(remote)
    let zone = try XCTUnwrap(diff.comments?.zone(thread: "T"))
    pumpMain(until: { surface.rows.block(ofZone: ObjectIdentifier(zone)) != nil }, "スレッドが置かれる")
    XCTAssertEqual(surface.rows.style(ofLine: 2), DiffStyle.added)
    XCTAssertEqual(surface.rows.lineSpan(ofLine: 2)?.override, DiffStyle.threadOverride)
    let spans = surface.rows.spans
    XCTAssertTrue(
      spans.filter { $0.line < 4 }.allSatisfy { $0.markGroup != nil }, "4 行は全部が区間の前後 3 行に入る")
    XCTAssertEqual(
      spans.last { $0.line <= 4 }?.markGroup, nil, "改行の後の空の行は GitHub の diff に無い")
  }

  func testThreadsOnBothSidesOfOneLineFollowTheirFirstCommentTime() throws {
    let remote = Remote()
    let thread = { (id: String, side: GitHubDiffSide, time: TimeInterval) in
      GitHubPullRequestReview.Thread(
        id: id, path: "a.txt", lines: .at(side, 1), isResolved: false, canReply: true,
        canResolve: true, canUnresolve: false,
        comments: [
          .init(
            id: "C_\(id)", author: "you", body: id, createdAt: Date(timeIntervalSince1970: time),
            isPending: false)
        ])
    }
    remote.threads = [thread("OLD", .old, 200), thread("NEW", .new, 100)]
    let (diff, surface) = try commentedDiff(remote)
    let old = try XCTUnwrap(diff.comments?.zone(thread: "OLD"))
    let new = try XCTUnwrap(diff.comments?.zone(thread: "NEW"))
    pumpMain(
      until: {
        surface.rows.block(ofZone: ObjectIdentifier(old)) != nil
          && surface.rows.block(ofZone: ObjectIdentifier(new)) != nil
      }, "両方のスレッドが置かれる")
    XCTAssertLessThan(
      try XCTUnwrap(surface.rows.block(ofZone: ObjectIdentifier(new))),
      try XCTUnwrap(surface.rows.block(ofZone: ObjectIdentifier(old))), "先に書かれた新しい側のスレッドが上")
  }

  func testAThreadGoneFromTheReviewLeavesTheLayer() throws {
    let remote = Remote()
    remote.threads = [
      GitHubPullRequestReview.Thread(
        id: "T", path: "a.txt", lines: .at(.new, 3), isResolved: false, canReply: true,
        canResolve: true, canUnresolve: false,
        comments: [.init(id: "C", author: "you", body: "本文", createdAt: Date(), isPending: false)])
    ]
    let (diff, _) = try commentedDiff(remote)
    let layer = try XCTUnwrap(diff.comments)
    XCTAssertNotNil(layer.zone(thread: "T"))
    remote.threads = []
    layer.state.reload()
    pumpMain(until: { layer.zone(thread: "T") == nil }, "消えたスレッドの絵の差し込みを手放す")
  }

  func testTheMarkOpensADraftThatWritesAThreadOnItsLine() throws {
    let remote = Remote()
    let (diff, surface) = try commentedDiff(remote)
    let window = try XCTUnwrap(surface.placed.view.window)
    window.makeFirstResponder(surface.placed.view)
    let layer = try XCTUnwrap(diff.comments)
    layer.surface(surface, didMarkFrom: .document(1), to: .document(1))
    let draft = try XCTUnwrap(layer.draft(at: .at(.new, 1)))
    XCTAssertEqual(surface.primary, .field(draft.composer.field.id), "欄に焦点が入る")
    surface.replaceText(of: draft.composer.field, with: "直す")
    XCTAssertTrue(window.performKeyEquivalent(with: .key("\r")))
    pumpMain(until: { layer.draft(at: .at(.new, 1)) == nil }, "通れば欄が閉じる")
    XCTAssertEqual(
      remote.writes,
      [.write(.addThread(path: "a.txt", lines: .at(.new, 2), commit: remote.head, body: "直す"))])
  }

  func testOldSideMarksWriteToTheOldSideLine() throws {
    let remote = Remote()
    let (diff, surface) = try commentedDiff(remote)
    let window = try XCTUnwrap(surface.placed.view.window)
    let layer = try XCTUnwrap(diff.comments)
    layer.surface(surface, didMarkFrom: .source(2), to: .source(2))
    let draft = try XCTUnwrap(layer.draft(at: .at(.old, 2)), "削除行「three」の下に開く")
    surface.replaceText(of: draft.composer.field, with: "消した行")
    draft.zone(.pressed(PrCommentControl.add))
    pumpMain(until: { layer.draft(at: .at(.old, 2)) == nil }, "通れば欄が閉じる")
    XCTAssertEqual(
      remote.writes,
      [.write(.addThread(path: "a.txt", lines: .at(.old, 3), commit: remote.head, body: "消した行"))])

    resize(window, width: Self.sideWidth)
    pumpMain(until: { diff.oldSurface != nil && layer.isSettled }, "並列の 2 面が揃う")
    layer.surface(try engine(diff.oldSurface), didMarkFrom: .document(1), to: .document(1))
    XCTAssertNotNil(layer.draft(at: .at(.old, 1)), "左の面の行は古い側の行")
    XCTAssertNil(layer.draft(at: .at(.new, 1)))
  }

  func testAFailedWriteKeepsTheDraftAndShowsTheFailure() throws {
    let remote = Remote()
    remote.failure = .unreachable
    let (diff, surface) = try commentedDiff(remote)
    let layer = try XCTUnwrap(diff.comments)
    layer.surface(surface, didMarkFrom: .document(0), to: .document(0))
    let draft = try XCTUnwrap(layer.draft(at: .at(.new, 0)))
    surface.replaceText(of: draft.composer.field, with: "残る")
    draft.zone(.pressed(PrCommentControl.add))
    pumpMain(until: { draft.band != nil }, "失敗が届く")
    XCTAssertIdentical(layer.draft(at: .at(.new, 0)), draft)
    XCTAssertEqual(draft.composer.text, "残る")
    XCTAssertFalse(draft.isWriting)
  }

  func testAFailedWriteFromACollapsedThreadOpensItToShowTheFailure() throws {
    let remote = Remote()
    remote.failure = .unreachable
    remote.threads = [
      GitHubPullRequestReview.Thread(
        id: "T", path: "a.txt", lines: .at(.new, 3), isResolved: true, canReply: true,
        canResolve: false, canUnresolve: true,
        comments: [.init(id: "C", author: "you", body: "本文", createdAt: Date(), isPending: false)])
    ]
    let (diff, _) = try commentedDiff(remote)
    let thread = try XCTUnwrap(diff.comments?.zone(thread: "T"))
    pumpMain(until: { thread.surface != nil }, "スレッドが置かれる")
    XCTAssertTrue(thread.isCollapsed, "前提: 解決済みのスレッドは畳んで出る")

    thread.zone(.pressed(PrCommentControl.resolve))
    pumpMain(until: { thread.band != nil }, "失敗が届く")
    XCTAssertEqual(remote.writes, [.write(.setResolved(thread: "T", false))])
    XCTAssertFalse(thread.isCollapsed, "帯を出すために開く")
    XCTAssertTrue(controls(of: thread).contains(.collapse), "開いた姿の絵になる")
    guard case .failure(let failure) = try XCTUnwrap(thread.band) else {
      return XCTFail("失敗の帯が出る")
    }
    let elements = thread.picture(width: 600).layers.flatMap { $0.layer.elements }
    let drawn = elements.compactMap { element -> String? in
      guard case .text(let text) = element else { return nil }
      return text.runs.map(\.string).joined()
    }
    XCTAssertTrue(drawn.contains { !$0.isEmpty && failure.hasPrefix($0) }, "失敗の文が絵に出る")
  }

  func testAnEmptyDraftClosesWhenItLosesFocus() throws {
    let (diff, surface) = try commentedDiff(Remote())
    let layer = try XCTUnwrap(diff.comments)
    layer.surface(surface, didMarkFrom: .document(0), to: .document(0))
    surface.replaceText(
      of: try XCTUnwrap(layer.draft(at: .at(.new, 0))).composer.field, with: " \n")
    surface.selectedRange = NSRange(location: 0, length: 0)
    XCTAssertNil(layer.draft(at: .at(.new, 0)), "空白と改行だけの欄は閉じる")
    layer.surface(surface, didMarkFrom: .document(0), to: .document(0))
    let draft = try XCTUnwrap(layer.draft(at: .at(.new, 0)))
    surface.replaceText(of: draft.composer.field, with: "書きかけ")
    surface.selectedRange = NSRange(location: 0, length: 0)
    XCTAssertIdentical(layer.draft(at: .at(.new, 0)), draft, "本文のある欄は残る")
  }

  func testABlankReplyCountsAsEmpty() throws {
    let remote = Remote()
    remote.threads = [
      GitHubPullRequestReview.Thread(
        id: "T", path: "a.txt", lines: .at(.new, 3), isResolved: false, canReply: true,
        canResolve: true, canUnresolve: false,
        comments: [.init(id: "C", author: "you", body: "本文", createdAt: Date(), isPending: false)])
    ]
    let (diff, _) = try commentedDiff(remote)
    let thread = try XCTUnwrap(diff.comments?.zone(thread: "T"))
    pumpMain(until: { thread.surface != nil }, "スレッドが置かれる")
    try XCTUnwrap(thread.surface).replaceText(of: thread.composer.field, with: " \n")
    for delivery in [GitHubReplyDelivery.published, .toPendingReview] {
      for resolve in [false, true] {
        thread.zone(.pressed(PrCommentControl.reply(delivery, resolve: resolve)))
      }
    }
    thread.zone(.pressed(PrCommentControl.resolve))
    pumpMain(until: { !remote.writes.isEmpty }, "解決が届く")
    XCTAssertEqual(remote.writes, [.write(.setResolved(thread: "T", true))])
  }

  func testARenameGitHubDoesNotSeeKeepsMarksAndThreadsOffTheOldSide() throws {
    let remote = Remote()
    remote.threads = [GitHubDiffSide.old, .new].map { side in
      GitHubPullRequestReview.Thread(
        id: "T_\(side)", path: "b.txt", lines: .at(side, 3), isResolved: false, canReply: true,
        canResolve: true, canUnresolve: false,
        comments: [
          .init(id: "C_\(side)", author: "you", body: "本文", createdAt: Date(), isPending: false)
        ])
    }
    let (diff, surface) = try commentedDiff(remote, path: "b.txt", change: .modified) {
      XCTAssertTrue(self.repo.git(["mv", "a.txt", "b.txt"]).isSuccess)
      try self.repo.write("b.txt", "one\ntwo\nTHREE\nfour\n")
    }
    let layer = try XCTUnwrap(diff.comments)
    XCTAssertEqual(layer.path, "b.txt")
    pumpMain(until: { layer.zone(thread: "T_new") != nil }, "新しい側のスレッドは置く")
    XCTAssertNil(layer.zone(thread: "T_old"))
    let removed = surface.rows.contents.flatMap { content -> [InsertedLine] in
      if case .lines(let lines) = content { lines } else { [] }
    }
    XCTAssertFalse(removed.isEmpty, "前提: 手元は rename として削除行を出す")
    XCTAssertFalse(removed.contains { $0.markGroup != nil })
    XCTAssertTrue(surface.rows.spans.contains { $0.markGroup != nil })
  }

  func testPressingAddTwiceWhileWritingWritesOneThread() throws {
    let remote = Remote()
    remote.holds = true
    let (diff, surface) = try commentedDiff(remote)
    let layer = try XCTUnwrap(diff.comments)
    layer.surface(surface, didMarkFrom: .document(1), to: .document(1))
    let draft = try XCTUnwrap(layer.draft(at: .at(.new, 1)))
    surface.replaceText(of: draft.composer.field, with: "一度だけ")
    draft.zone(.pressed(PrCommentControl.add))
    XCTAssertTrue(draft.isWriting)
    draft.zone(.pressed(PrCommentControl.add))

    remote.holds = false
    while !remote.held.isEmpty { remote.held.removeFirst()() }
    pumpMain(until: { layer.draft(at: .at(.new, 1)) == nil }, "通れば欄が閉じる")
    XCTAssertEqual(remote.writes.count, 1)
  }
}

extension GitHubPullRequestContent {
  func withHead(_ head: String) -> GitHubPullRequestContent {
    GitHubPullRequestContent(
      nodeID: nodeID, number: number, title: title, url: url, isDraft: isDraft, state: state,
      body: body, author: author, baseRefName: baseRefName, headRefName: headRefName,
      baseCommit: baseCommit, headCommit: head, commitCount: commitCount + 1, commits: commits,
      files: files)
  }
}
