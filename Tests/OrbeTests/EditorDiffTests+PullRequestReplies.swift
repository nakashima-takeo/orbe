import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorDiffTests {
  private func replyableThread() -> GitHubPullRequestReview.Thread {
    GitHubPullRequestReview.Thread(
      id: "T", path: "a.txt", lines: .at(.new, 3), isResolved: false, canReply: true,
      canResolve: true, canUnresolve: false,
      comments: [.init(id: "C", author: "you", body: "本文", createdAt: Date(), isPending: false)])
  }

  private struct TypedReply {
    let layer: PrCommentLayer
    let surface: MetalTextSurface
    let window: NSWindow
    let zone: PrCommentZone
  }

  private func typedReply(_ remote: Remote, _ body: String) throws -> TypedReply {
    remote.threads = [replyableThread()]
    let (diff, surface) = try commentedDiff(remote)
    let window = try XCTUnwrap(surface.placed.view.window)
    let zone = try XCTUnwrap(diff.comments?.zone(thread: "T"))
    pumpMain(until: { surface.rows.block(ofZone: ObjectIdentifier(zone)) != nil }, "スレッドが置かれる")
    window.makeFirstResponder(surface.placed.view)
    surface.focus(zone.composer.field)
    surface.replaceText(of: zone.composer.field, with: body)
    return TypedReply(
      layer: try XCTUnwrap(diff.comments), surface: surface, window: window, zone: zone)
  }

  private func reply(_ body: String, _ delivery: GitHubReplyDelivery, resolve: Bool = false)
    -> FakeReviewRequest
  {
    .reply(GitHubReply(thread: "T", body: body, delivery: delivery, resolve: resolve))
  }

  func testAfterAConflictCommandReturnAgainAddsTheKeptReplyToThePendingReview() throws {
    let remote = Remote()
    remote.holds = true
    let typed = try typedReply(remote, "返信")
    let (surface, window, zone) = (typed.surface, typed.window, typed.zone)
    remote.pendingReview = .init(id: "PRR_elsewhere", commentCount: 1)
    remote.replyOutcome = .pendingReviewExists

    XCTAssertTrue(window.performKeyEquivalent(with: .key("\r")))
    XCTAssertEqual(remote.writes, [reply("返信", .published)])
    remote.held.removeFirst()()
    XCTAssertEqual(zone.band, .conflict)
    XCTAssertEqual(zone.composer.text, "返信")
    XCTAssertEqual(surface.primary, .field(zone.composer.field.id), "フォーカスが欄に戻る")

    remote.holds = false
    remote.replyOutcome = nil
    XCTAssertTrue(window.performKeyEquivalent(with: .key("\r")))
    pumpMain(until: { remote.writes.count == 2 }, "2 回目の返信が届く")
    XCTAssertEqual(remote.writes.last, reply("返信", .toPendingReview))
  }

  func testAFailedReplyDoesNotTakeFocusFromAFieldOpenedWhileSending() throws {
    let remote = Remote()
    remote.holds = true
    let typed = try typedReply(remote, "返信")
    let (layer, surface, zone) = (typed.layer, typed.surface, typed.zone)
    remote.replyOutcome = .failed(.unreachable)
    XCTAssertTrue(typed.window.performKeyEquivalent(with: .key("\r")))
    layer.surface(surface, didMarkFrom: .document(1), to: .document(1))
    let draft = try XCTUnwrap(layer.draft(at: .at(.new, 1)))
    XCTAssertEqual(surface.primary, .field(draft.composer.field.id), "前提: 開いた欄にフォーカスが在る")

    remote.held.removeFirst()()
    XCTAssertNotNil(zone.band, "前提: 失敗が届いた")
    XCTAssertEqual(surface.primary, .field(draft.composer.field.id))
    XCTAssertIdentical(layer.draft(at: .at(.new, 1)), draft)
  }

  func testWhenOnlyTheResolveFailsTheFieldEmptiesAndTheBandTellsIt() throws {
    let remote = Remote()
    let zone = try typedReply(remote, "返信").zone
    remote.replyOutcome = .repliedOnly(.unreachable)

    zone.zone(.pressed(PrCommentControl.reply(.published, resolve: true)))
    pumpMain(until: { !zone.isWriting }, "結果が届く")
    XCTAssertEqual(remote.writes, [reply("返信", .published, resolve: true)])
    XCTAssertEqual(zone.composer.text, "")
    guard case .failure = zone.band else { return XCTFail("失敗の帯が出る") }
  }

  func testWhenTheResolveThatTimedOutHadLandedNoBandTellsOfAFailure() throws {
    let remote = Remote()
    let zone = try typedReply(remote, "返信").zone
    remote.replyOutcome = .repliedOnly(.timedOut)
    let thread = replyableThread()
    remote.threads = [
      GitHubPullRequestReview.Thread(
        id: thread.id, path: thread.path, lines: thread.lines, isResolved: true, canReply: true,
        canResolve: false, canUnresolve: true, comments: thread.comments)
    ]

    zone.zone(.pressed(PrCommentControl.reply(.published, resolve: true)))
    pumpMain(until: { !zone.isWriting }, "結果が届く")
    XCTAssertEqual(zone.composer.text, "")
    XCTAssertNil(zone.band)
  }

  func testCommandReturnInAThreadThatArrivesWithAPendingReviewAddsToIt() throws {
    let remote = Remote()
    remote.threads = [replyableThread()]
    let (diff, surface) = try commentedDiff(remote)
    let layer = try XCTUnwrap(diff.comments)
    let window = try XCTUnwrap(surface.placed.view.window)
    let first = replyableThread()
    remote.threads.append(
      GitHubPullRequestReview.Thread(
        id: "U", path: first.path, lines: .at(.new, 1), isResolved: false, canReply: true,
        canResolve: true, canUnresolve: false, comments: first.comments))
    remote.pendingReview = .init(id: "PRR_elsewhere", commentCount: 1)
    remote.holdsReviews = true
    layer.state.reload()
    pumpMain(
      until: { !layer.state.isReading && !remote.heldReviews.isEmpty },
      "前提: PR の中身の答えが届き、レビューのやりとりの答えを留めている")
    remote.holdsReviews = false
    remote.heldReviews.removeFirst()()
    pumpMain(
      until: {
        layer.zone(thread: "U").map { surface.rows.block(ofZone: ObjectIdentifier($0)) != nil }
          ?? false
      }, "届いたスレッドが置かれる")
    let zone = try XCTUnwrap(layer.zone(thread: "U"))

    window.makeFirstResponder(surface.placed.view)
    surface.focus(zone.composer.field)
    surface.replaceText(of: zone.composer.field, with: "返信")
    XCTAssertTrue(window.performKeyEquivalent(with: .key("\r")))
    pumpMain(until: { !remote.writes.isEmpty }, "返信が届く")
    XCTAssertEqual(
      remote.writes,
      [.reply(GitHubReply(thread: "U", body: "返信", delivery: .toPendingReview, resolve: false))])
  }

  func testAPullRequestThatIsNoLongerTheWorktreesTakesPublishedRepliesButNotStackedOnes() throws {
    let remote = Remote()
    let typed = try typedReply(remote, "返信")
    let (layer, zone) = (typed.layer, typed.zone)
    XCTAssertTrue(repo.git(["switch", "-q", "main"]).isSuccess)
    pumpMain(until: { !layer.isCurrentPullRequest }, "前提: ブランチを切り替えると今の PR でなくなる")

    zone.zone(.pressed(PrCommentControl.reply(.toPendingReview, resolve: false)))
    XCTAssertEqual(remote.writes, [])
    XCTAssertTrue(
      [Language.ja, .en].map { PrCommentBand.failure(L10n.string(.editorPrThreadNotCurrent, $0)) }
        .contains(zone.band),
      "送れる所を告げる")
    XCTAssertEqual(zone.composer.text, "返信")

    zone.zone(.pressed(PrCommentControl.reply(.published, resolve: false)))
    pumpMain(until: { !remote.writes.isEmpty }, "すぐ公開する返信が届く")
    XCTAssertEqual(remote.writes, [reply("返信", .published)])
  }
}
