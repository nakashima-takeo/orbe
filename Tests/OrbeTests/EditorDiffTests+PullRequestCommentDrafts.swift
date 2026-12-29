import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorDiffTests {
  private var replyable: GitHubPullRequestReview.Thread {
    GitHubPullRequestReview.Thread(
      id: "T", path: "a.txt", lines: .at(.new, 3), isResolved: false, canReply: true,
      canResolve: true, canUnresolve: false,
      comments: [
        .init(
          id: "C", author: "you", body: "本文", createdAt: Date(), isPending: false, canEdit: true)
      ])
  }

  private func waitPlaced(
    _ diff: EditorDiff, _ zones: [PrCommentZone], _ message: String,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    pumpMain(
      until: {
        guard let surface = diff.newSurface as? MetalTextSurface else { return false }
        return zones.allSatisfy { surface.rows.block(ofZone: ObjectIdentifier($0)) != nil }
      }, message, file: file, line: line)
  }

  func testDraftsSurviveClosingTheDiff() throws {
    let remote = Remote()
    remote.threads = [replyable]
    let (diff, tab) = try commentedTab(remote)
    let layer = try XCTUnwrap(diff.comments)
    let surface = try engine(diff.newSurface)
    let reply = try XCTUnwrap(layer.zone(thread: "T"))
    waitPlaced(diff, [reply], "スレッドが置かれる")
    surface.replaceText(of: reply.composer.field, with: "返信の書きかけ")
    layer.surface(surface, didMarkFrom: .document(1), to: .document(1))
    surface.replaceText(
      of: try XCTUnwrap(layer.draft(at: .at(.new, 1))).composer.field, with: "コメントの書きかけ")
    layer.surface(surface, didMarkFrom: .document(0), to: .document(0))
    let cancelled = try XCTUnwrap(layer.draft(at: .at(.new, 0)))
    surface.replaceText(of: cancelled.composer.field, with: "取り消す書きかけ")
    cancelled.zone(.pressed(PrCommentControl.cancel))

    tab.group.editor.closeDiff(on: .pullRequest)
    let (reopened, _) = try open(layer.state, into: tab)
    let next = try XCTUnwrap(reopened.comments)
    XCTAssertFalse(next === layer, "前提: 開き直した diff は別の層を持つ")
    let nextReply = try XCTUnwrap(next.zone(thread: "T"))
    let comment = try XCTUnwrap(next.draft(at: .at(.new, 1)))
    waitPlaced(reopened, [nextReply, comment], "返信欄と新しいコメントの欄が置かれる")
    XCTAssertEqual(nextReply.composer.text, "返信の書きかけ")
    XCTAssertEqual(comment.composer.text, "コメントの書きかけ")
    XCTAssertNil(next.draft(at: .at(.new, 0)), "取り消した欄は出ない")
  }

  func testADraftShowsInEveryDiffOfTheSameFile() throws {
    let remote = Remote()
    remote.threads = [replyable]
    let (first, surface) = try commentedDiff(remote)
    let layer = try XCTUnwrap(first.comments)
    let mine = try XCTUnwrap(layer.zone(thread: "T"))
    waitPlaced(first, [mine], "スレッドが置かれる")
    surface.replaceText(of: mine.composer.field, with: "一つ目で打った返信")
    layer.surface(surface, didMarkFrom: .document(1), to: .document(1))
    let draft = try XCTUnwrap(layer.draft(at: .at(.new, 1)))
    surface.replaceText(of: draft.composer.field, with: "一つ目で打ったコメント")
    mine.zone(.pressed(PrCommentControl.edit(comment: "C")))
    surface.replaceText(of: try XCTUnwrap(mine.editors["C"]).composer.field, with: "一つ目で直した本文")

    let (second, _) = try open(layer.state)
    let other = try XCTUnwrap(second.comments)
    let otherReply = try XCTUnwrap(other.zone(thread: "T"))
    let otherDraft = try XCTUnwrap(other.draft(at: .at(.new, 1)))
    waitPlaced(second, [otherReply, otherDraft], "後から開いた diff に返信欄と新しいコメントの欄が置かれる")
    XCTAssertEqual(otherReply.composer.text, "一つ目で打った返信")
    XCTAssertEqual(otherDraft.composer.text, "一つ目で打ったコメント")
    let otherEdit = try XCTUnwrap(otherReply.editors["C"]).composer
    XCTAssertEqual(otherEdit.text, "一つ目で直した本文")

    let otherSurface = try engine(second.newSurface)
    otherSurface.replaceText(of: otherReply.composer.field, with: "二つ目で直した返信")
    otherSurface.replaceText(of: otherDraft.composer.field, with: "二つ目で直したコメント")
    otherSurface.replaceText(of: otherEdit.field, with: "二つ目で直した本文")
    XCTAssertEqual(mine.composer.text, "二つ目で直した返信")
    XCTAssertEqual(draft.composer.text, "二つ目で直したコメント")
    XCTAssertEqual(mine.editors["C"]?.composer.text, "二つ目で直した本文")
  }

  func testADraftSentFromOneDiffIsSentOnceAndLeavesEveryDiff() throws {
    let remote = Remote()
    remote.threads = [replyable]
    let (first, surface) = try commentedDiff(remote)
    let layer = try XCTUnwrap(first.comments)
    let mine = try XCTUnwrap(layer.zone(thread: "T"))
    waitPlaced(first, [mine], "スレッドが置かれる")
    surface.replaceText(of: mine.composer.field, with: "返信")
    layer.surface(surface, didMarkFrom: .document(1), to: .document(1))
    let draft = try XCTUnwrap(layer.draft(at: .at(.new, 1)))
    surface.replaceText(of: draft.composer.field, with: "コメント")
    let (second, _) = try open(layer.state)
    let other = try XCTUnwrap(second.comments)
    let otherReply = try XCTUnwrap(other.zone(thread: "T"))
    let otherDraft = try XCTUnwrap(other.draft(at: .at(.new, 1)))
    waitPlaced(second, [otherReply, otherDraft], "前提: もう片方にも書きかけが出る")

    remote.holds = true
    mine.zone(.pressed(PrCommentControl.reply(.toPendingReview, resolve: false)))
    otherReply.zone(.pressed(PrCommentControl.reply(.toPendingReview, resolve: false)))
    draft.zone(.pressed(PrCommentControl.add))
    otherDraft.zone(.pressed(PrCommentControl.add))
    remote.holds = false
    pumpMain(
      until: {
        while !remote.held.isEmpty { remote.held.removeFirst()() }
        return mine.composer.text.isEmpty && otherReply.composer.text.isEmpty
          && layer.draft(at: .at(.new, 1)) == nil && other.draft(at: .at(.new, 1)) == nil
      }, "通れば両方の返信欄が空になり、両方の新しいコメントの欄が閉じる")
    XCTAssertEqual(
      remote.writes,
      [
        .reply(GitHubReply(thread: "T", body: "返信", delivery: .toPendingReview, resolve: false)),
        .write(.addThread(path: "a.txt", lines: .at(.new, 2), commit: remote.head, body: "コメント")),
      ])
  }

  func testAReplySentJustBeforeTheDiffClosesIsGoneOnceItGoesThrough() throws {
    let remote = Remote()
    remote.threads = [replyable]
    remote.holds = true
    weak var closed: PrCommentLayer?
    let (state, tab) = try { () throws -> (PullRequestState, WorkspaceTab) in
      let (diff, tab) = try commentedTab(remote)
      let layer = try XCTUnwrap(diff.comments)
      closed = layer
      let zone = try XCTUnwrap(layer.zone(thread: "T"))
      waitPlaced(diff, [zone], "スレッドが置かれる")
      try engine(diff.newSurface).replaceText(of: zone.composer.field, with: "一度だけ")
      zone.zone(.pressed(PrCommentControl.reply(.toPendingReview, resolve: false)))
      tab.group.editor.closeDiff(on: .pullRequest)
      return (layer.state, tab)
    }()
    XCTAssertNil(closed, "前提: 閉じた diff の層は残っていない")

    remote.holds = false
    while !remote.held.isEmpty { remote.held.removeFirst()() }
    pumpMain(until: { !state.isWritingReview(.thread("T")) }, "返信が通る")
    let (reopened, _) = try open(state, into: tab)
    let zone = try XCTUnwrap(reopened.comments?.zone(thread: "T"))
    waitPlaced(reopened, [zone], "スレッドが置かれる")
    XCTAssertEqual(zone.composer.text, "")
    XCTAssertEqual(
      remote.writes,
      [
        .reply(
          GitHubReply(thread: "T", body: "一度だけ", delivery: .toPendingReview, resolve: false))
      ])
  }

  func testAReplyDraftToADeletedThreadReappearsInTheReopenedDiff() throws {
    let remote = Remote()
    remote.threads = [replyable]
    let (diff, tab) = try commentedTab(remote)
    let layer = try XCTUnwrap(diff.comments)
    let surface = try engine(diff.newSurface)
    let zone = try XCTUnwrap(layer.zone(thread: "T"))
    waitPlaced(diff, [zone], "スレッドが置かれる")
    let block = surface.rows.block(ofZone: ObjectIdentifier(zone))
    surface.replaceText(of: zone.composer.field, with: "返信の書きかけ")
    remote.threads = []
    layer.state.reload()
    pumpMain(until: { zone.notice == .deleted }, "前提: 消えたスレッドの書きかけが残る")

    tab.group.editor.closeDiff(on: .pullRequest)
    let (reopened, _) = try open(layer.state, into: tab)
    let next = try XCTUnwrap(reopened.comments?.zone(thread: "T"))
    waitPlaced(reopened, [next], "消えたスレッドの返信欄が置かれる")
    XCTAssertEqual(next.composer.text, "返信の書きかけ")
    XCTAssertEqual(next.notice, .deleted)
    XCTAssertEqual(
      try engine(reopened.newSurface).rows.block(ofZone: ObjectIdentifier(next)), block,
      "消える前にスレッドを置いていた行の下")
  }
}
