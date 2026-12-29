import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorDiffTests {
  func push(
    _ text: String, _ remote: Remote, _ diff: EditorDiff, observe: () -> Void = {}
  ) throws {
    try repo.write("a.txt", text)
    XCTAssertTrue(repo.git(["commit", "-qam", "push"]).isSuccess)
    remote.head = repo.head()
    let content = try XCTUnwrap(remote.content)
    remote.content = GitHubPullRequestContent(
      nodeID: content.nodeID, number: content.number, title: content.title, url: content.url,
      isDraft: false, state: .open, body: "", author: content.author,
      baseRefName: content.baseRefName, headRefName: content.headRefName,
      baseCommit: content.baseCommit, headCommit: remote.head, commitCount: 2, commits: [],
      files: content.files)
    try XCTUnwrap(diff.comments).state.reload()
    pumpMain(
      until: {
        observe()
        return self.text(diff.newRevision) == text && diff.comments?.isSettled == true
      },
      "新しい先頭の版と、欄の行の移しが揃う")
  }

  func testAPushMovesADraftToItsLineInTheNewHead() throws {
    let remote = Remote()
    let (diff, surface) = try commentedDiff(remote)
    let layer = try XCTUnwrap(diff.comments)
    layer.surface(surface, didMarkFrom: .document(3), to: .document(3))
    let draft = try XCTUnwrap(layer.draft(at: .at(.new, 3)))
    surface.replaceText(of: draft.composer.field, with: "書きかけ")

    try push("zero\none\ntwo\nTHREE\nfour\n", remote, diff)
    XCTAssertIdentical(layer.draft(at: .at(.new, 4)), draft, "行「four」は 1 行下へ移った")
    XCTAssertEqual(draft.composer.text, "書きかけ")
    XCTAssertNil(draft.notice)
    draft.zone(.pressed(PrCommentControl.add))
    pumpMain(until: { layer.draft(at: .at(.new, 4)) == nil }, "通れば欄が閉じる")
    XCTAssertEqual(
      remote.writes,
      [.write(.addThread(path: "a.txt", lines: .at(.new, 5), commit: remote.head, body: "書きかけ"))])
  }

  func testAPushThatRewritesTheLineKeepsTheDraftButStopsItsWrite() throws {
    let remote = Remote()
    let (diff, surface) = try commentedDiff(remote)
    let layer = try XCTUnwrap(diff.comments)
    layer.surface(surface, didMarkFrom: .document(2), to: .document(2))
    let draft = try XCTUnwrap(layer.draft(at: .at(.new, 2)))
    surface.replaceText(of: draft.composer.field, with: "書きかけ")

    try push("one\ntwo\nTRES\nfour\n", remote, diff)
    XCTAssertIdentical(layer.draft(at: .at(.new, 2)), draft, "書き換えられた区間の終わりの行の下に残る")
    XCTAssertEqual(draft.composer.text, "書きかけ")
    XCTAssertEqual(draft.notice, .lineGone)
    draft.zone(.pressed(PrCommentControl.add))
    XCTAssertEqual(remote.writes, [], "行が現在の diff に無い欄は送れない")
    draft.zone(.pressed(PrCommentControl.cancel))
    XCTAssertNil(layer.draft(at: .at(.new, 2)))
  }

  func testARetargetedBaseMovesAnOldSideDraft() throws {
    let first = repo.head()
    try repo.write("a.txt", "zero\none\ntwo\nthree\nfour\n")
    XCTAssertTrue(repo.git(["commit", "-qam", "zero"]).isSuccess)
    let remote = Remote()
    let (diff, _) = try commentedDiff(remote) {
      try self.repo.write("a.txt", "zero\none\ntwo\nTHREE\nfour\n")
    }
    let layer = try XCTUnwrap(diff.comments)
    layer.openDraft(.at(.old, 1))
    let draft = try XCTUnwrap(layer.draft(at: .at(.old, 1)))
    try XCTUnwrap(draft.surface).replaceText(of: draft.composer.field, with: "古い側")

    let content = try XCTUnwrap(remote.content)
    remote.content = GitHubPullRequestContent(
      nodeID: content.nodeID, number: content.number, title: content.title, url: content.url,
      isDraft: false, state: .open, body: "", author: content.author,
      baseRefName: "release", headRefName: content.headRefName, baseCommit: first,
      headCommit: content.headCommit, commitCount: 2, commits: [], files: content.files)
    layer.state.reload()
    pumpMain(
      until: { self.text(diff.old) == "one\ntwo\nthree\nfour\n" && layer.isSettled },
      "付け替えたベースの版と、欄の行の移しが揃う")
    XCTAssertIdentical(layer.draft(at: .at(.old, 0)), draft, "行「one」は 1 行上へ移った")
    XCTAssertNil(draft.notice)
    draft.zone(.pressed(PrCommentControl.add))
    pumpMain(until: { layer.draft(at: .at(.old, 0)) == nil }, "通れば欄が閉じる")
    XCTAssertEqual(
      remote.writes,
      [.write(.addThread(path: "a.txt", lines: .at(.old, 1), commit: remote.head, body: "古い側"))])
  }

  func testADraftCountedOnOtherEndsIsNotWritten() throws {
    let remote = Remote()
    let (diff, _) = try commentedDiff(remote)
    let layer = try XCTUnwrap(diff.comments)
    layer.openDraft(.at(.old, 1))
    let draft = try XCTUnwrap(layer.draft(at: .at(.old, 1)))
    try XCTUnwrap(draft.surface).replaceText(of: draft.composer.field, with: "古い側")

    let content = try XCTUnwrap(remote.content)
    remote.content = GitHubPullRequestContent(
      nodeID: content.nodeID, number: content.number, title: content.title, url: content.url,
      isDraft: false, state: .open, body: "", author: content.author,
      baseRefName: content.baseRefName, headRefName: content.headRefName,
      baseCommit: String(repeating: "1", count: 40), headCommit: content.headCommit,
      commitCount: 1, commits: [], files: content.files)
    layer.state.reload()
    pumpMain(
      until: { if case .failed = layer.state.bounds { true } else { false } },
      "前提: 付け替えたベースの両端を求められない")
    draft.zone(.pressed(PrCommentControl.add))
    XCTAssertEqual(remote.writes, [])
    XCTAssertNotNil(draft.band, "最新の内容を読み込んでからやり直すよう告げる")
  }

  func testAThreadWithAReplyDraftStaysWhenItCannotBePlaced() throws {
    let remote = Remote()
    let thread = { (line: Int?) in
      GitHubPullRequestReview.Thread(
        id: "T", path: "a.txt", lines: line.map { .at(.new, $0) }, isResolved: false,
        canReply: true,
        canResolve: true, canUnresolve: false,
        comments: [.init(id: "C", author: "you", body: "本文", createdAt: Date(), isPending: false)])
    }
    remote.threads = [thread(3)]
    let (diff, surface) = try commentedDiff(remote)
    let zone = try XCTUnwrap(diff.comments?.zone(thread: "T"))
    pumpMain(until: { surface.rows.block(ofZone: ObjectIdentifier(zone)) != nil }, "スレッドが置かれる")
    surface.replaceText(of: zone.composer.field, with: "返信の書きかけ")

    remote.threads = [thread(nil)]
    try push("one\ntwo\nTRES\nfour\n", remote, diff)
    let next = try engine(diff.newSurface)
    pumpMain(
      until: { next.rows.block(ofZone: ObjectIdentifier(zone)) != nil }, "置けなくなったスレッドが残る")
    XCTAssertEqual(zone.notice, .detached)
    XCTAssertEqual(zone.composer.text, "返信の書きかけ")
    remote.failure = .unreachable
    zone.zone(.pressed(PrCommentControl.reply(.toPendingReview, resolve: false)))
    XCTAssertEqual(
      remote.writes,
      [
        .reply(
          GitHubReply(
            thread: "T", body: "返信の書きかけ", delivery: .toPendingReview, resolve: false))
      ], "行に付いていなくても返信は送る")
    pumpMain(until: { zone.band != nil }, "前提: 返信が通らず、書きかけが残る")

    remote.threads = []
    try XCTUnwrap(diff.comments).state.reload()
    pumpMain(until: { zone.notice == .deleted }, "消えたスレッドの書きかけが残る")
    XCTAssertEqual(zone.composer.text, "返信の書きかけ")
    XCTAssertNotNil(next.rows.block(ofZone: ObjectIdentifier(zone)))
    zone.zone(.pressed(PrCommentControl.reply(.toPendingReview, resolve: false)))
    XCTAssertEqual(remote.writes.count, 1, "消えたスレッドへは書かない")
  }

  func testAPushThatMovesTheThreadKeepsTheReplyFocused() throws {
    try assertAPushKeepsTheReplyFocused(side: false)
  }

  func testAPushInSideBySideKeepsTheReplyFocused() throws {
    try assertAPushKeepsTheReplyFocused(side: true)
  }

  private func assertAPushKeepsTheReplyFocused(side: Bool) throws {
    let thread = { (line: Int) in
      GitHubPullRequestReview.Thread(
        id: "T", path: "a.txt", lines: .at(.new, line), isResolved: false, canReply: true,
        canResolve: true, canUnresolve: false,
        comments: [.init(id: "C", author: "you", body: "本文", createdAt: Date(), isPending: false)])
    }
    let remote = Remote()
    remote.threads = [thread(3)]
    let (diff, surface) = try commentedDiff(remote, width: side ? Self.sideWidth : 900)
    let window = try XCTUnwrap(surface.placed.view.window)
    let zone = try XCTUnwrap(diff.comments?.zone(thread: "T"))
    pumpMain(until: { surface.rows.block(ofZone: ObjectIdentifier(zone)) != nil }, "スレッドが置かれる")
    window.makeFirstResponder(surface.placed.view)
    surface.focus(zone.composer.field)
    surface.replaceText(of: zone.composer.field, with: "返信の書きかけ")

    remote.threads = [thread(4)]
    try push("zero\none\ntwo\nTHREE\nfour\n", remote, diff)
    pumpMain(until: { diff.carried == nil }, "位置を引き継ぎ終える")
    XCTAssertFalse(try engine(diff.newSurface) === surface, "前提: 新しい側の面が作り直された")
    window.firstResponder?.insertText("続き")
    XCTAssertTrue(zone.composer.text.contains("返信の書きかけ"), "書きかけが残る")
    XCTAssertTrue(zone.composer.text.contains("続き"), "窓で打つ字は返信欄に届く")
  }

  func testAPushInSideBySideKeepsTheLineBeingReadBelowAnOldSideThread() throws {
    let lines = (0..<200).map { "l\($0)" }
    try repo.write("a.txt", lines.joined(separator: "\n") + "\n")
    XCTAssertTrue(repo.git(["commit", "-qam", "lines"]).isSuccess)
    var head = Array(lines[0..<50] + lines[55...])
    let remote = Remote()
    remote.threads = [
      GitHubPullRequestReview.Thread(
        id: "T", path: "a.txt", lines: .at(.old, 53), isResolved: false, canReply: true,
        canResolve: true, canUnresolve: false,
        comments: [
          .init(
            id: "C", author: "you", body: (0..<6).map { "段落 \($0)" }.joined(separator: "\n\n"),
            createdAt: Date(), isPending: false)
        ])
    ]
    let (diff, _) = try commentedDiff(remote, width: Self.sideWidth) {
      try self.repo.write("a.txt", head.joined(separator: "\n") + "\n")
    }
    let zone = try XCTUnwrap(diff.comments?.zone(thread: "T"))
    pumpMain(
      until: {
        guard let left = diff.oldSurface as? MetalTextSurface else { return false }
        return left.rows.block(ofZone: ObjectIdentifier(zone)) != nil
          && diff.comments?.isSettled == true
      }, "前提: 左の面に古い側のスレッドが置かれる")
    openAllFolds(diff)
    let before = try engine(diff.newSurface)
    let reading = LineRow(line: 120)
    before.flush()
    before.scroll(to: before.position(ofLineRow: reading))
    before.flush()
    XCTAssertEqual(before.lineRow(of: before.viewport.top), reading, "前提: スレッドより下の行を読む")

    head[145] = "L"
    try push(head.joined(separator: "\n") + "\n", remote, diff)
    pumpMain(until: { diff.newSurface !== before && diff.carried == nil }, "新しい側の面が作り直される")
    let after = try engine(diff.newSurface)
    after.flush()
    XCTAssertEqual(after.lineRow(of: after.viewport.top), reading)
  }

  func testAPushKeepsTheRemovedLineBeingReadAboveADraft() throws {
    let lines = (0..<200).map { "l\($0)" }
    try repo.write("a.txt", lines.joined(separator: "\n") + "\n")
    XCTAssertTrue(repo.git(["commit", "-qam", "lines"]).isSuccess)
    var head = Array(lines[0..<50] + lines[55...])
    let remote = Remote()
    let (diff, before) = try commentedDiff(remote) {
      try self.repo.write("a.txt", head.joined(separator: "\n") + "\n")
    }
    let layer = try XCTUnwrap(diff.comments)
    layer.openDraft(.at(.old, 53))
    let draft = try XCTUnwrap(layer.draft(at: .at(.old, 53)))
    before.replaceText(of: draft.composer.field, with: "書きかけ")
    pumpMain(until: { draft.surface != nil && layer.isSettled }, "4 本目の削除行の下に欄")
    let reading = LineRow(line: 50, offset: -4)
    before.flush()
    before.scroll(to: before.position(ofLineRow: reading))
    before.flush()
    XCTAssertEqual(before.lineRow(of: before.viewport.top), reading, "前提: 2 本目の削除行「l51」を読む")

    head[150] = "L"
    var vanished = false
    try push(head.joined(separator: "\n") + "\n", remote, diff) {
      guard let surface = diff.newSurface as? MetalTextSurface else { return }
      let placed = surface.rows.contents.contains {
        if case .zone(let id) = $0 { return id == ObjectIdentifier(draft) }
        return false
      }
      if !placed { vanished = true }
    }
    XCTAssertFalse(vanished, "push を読んで diff が新しい版を見せるまでの間も、欄は並びから外れない")
    pumpMain(until: { diff.newSurface !== before && diff.carried == nil }, "面が作り直される")
    let after = try engine(diff.newSurface)
    after.flush()
    XCTAssertEqual(after.lineRow(of: after.viewport.top), reading)
  }
}
