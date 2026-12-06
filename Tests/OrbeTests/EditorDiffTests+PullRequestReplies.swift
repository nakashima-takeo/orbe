import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// PR のスレッドの返信欄の届け先と、返信の結果の出し方——⌘↵ は、PR ごとの状態が知っている未送信のレビューの有無で、すぐ公開
/// するか未送信のレビューへ積むかを決める。返信が通らなかったら本文を欄に残して帯で知らせ、押す前に欄に在った
/// フォーカスを欄へ戻す。
///
/// 壊れると何が起きるか: 未送信のレビューに積むつもりの返信が、すぐ公開される（取り消せない）。競合の後に ⌘↵ を押し直しても
/// 何も起きない・また競合する。返信を送っている間に開いた欄からフォーカスを奪い、変換中の字が確定し、空の新しいコメントの欄が
/// 閉じる。返信は通って欄が空になったのに、スレッドが未解決のままであることが分からない。worktree の今の PR でない PR で、Orbe から
/// 送れない未送信のレビューへ返信を積む。
extension EditorDiffTests {
  /// 新しい側の行 3 の、解決できる未解決のスレッド「T」。
  private func replyableThread() -> GitHubPullRequestReview.Thread {
    GitHubPullRequestReview.Thread(
      id: "T", path: "a.txt", lines: .at(.new, 3), isResolved: false, canReply: true,
      canResolve: true, canUnresolve: false,
      comments: [.init(id: "C", author: "you", body: "本文", createdAt: Date(), isPending: false)])
  }

  /// 返信欄に字を打った、スレッド「T」の PR の diff。
  private struct TypedReply {
    let layer: PrCommentLayer
    let surface: MetalTextSurface
    let window: NSWindow
    let zone: PrCommentZone
  }

  /// スレッド「T」の PR の diff を開き、返信欄にフォーカスを入れて `body` を打つ。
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

  /// PR ごとの状態が未送信のレビューを知らない間、返信欄の ⌘↵ はすぐ公開する返信を送る。GitHub の画面などで作られた未送信の
  /// レビューのために競合したら、本文は欄に残り、競合の帯が出て、フォーカスが欄に戻る。そのまま ⌘↵ を押し直すと、同じ本文を
  /// 未送信のレビューへ積む。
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

  /// 返信を送っている間に利用者が新しいコメントの欄を開いていたら、返信が通らなくても、フォーカスを返信欄へ戻さない（開いた欄
  /// は空のまま開いている）。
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
    // 対: testAfterAConflictCommandReturnAgainAddsTheKeptReplyToThePendingReview が、同じ時点（返信の答えを返した直後）で
    // フォーカスが返信欄に戻ることを、待たずに確かめている。そちらが待たずには成り立たなくなったら、この確かめは、フォーカスを
    // 戻す処理が走る前に行われていて、戻さないことを確かめていない。そのときは、両方とも同じ待ち方に直す。
    XCTAssertEqual(surface.primary, .field(draft.composer.field.id))
    XCTAssertIdentical(layer.draft(at: .at(.new, 1)), draft)
  }

  /// 「返信して解決」の返信だけが通り、解決が通らなければ、欄は空になり（返信は GitHub に書かれた）、スレッドを解決できなかった
  /// ことを帯で知らせる。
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

  /// 「返信して解決」の解決が時間切れでも、読み直したスレッドが解決済みなら（解決は届いていた）、欄は空になり、解決できなかった
  /// とは告げない。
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

  /// 読み直しで届いた、まだ欄の無いスレッドの返信欄も、同じ読み直しで知った未送信のレビューへ ⌘↵ で積む（届け先は、同じ PR の
  /// どのスレッドでも同じ）。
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
    // PR の中身の答えを先に、レビューのやりとり（スレッドと未送信のレビュー）の答えを後に返す——逆の順では、後に届く中身の
    // 答えで欄が組み直され、そのとき未送信のレビューが写るので、欄を作るときに写さない誤りが隠れる。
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

  /// diff の PR が、diff の根の worktree（ブランチ feat）の今の PR でなくなったら（ブランチを切り替えた後）、未送信のレビューへ
  /// 積む返信は GitHub に書かず、PR のブランチの worktree か GitHub で送るよう告げ、本文を残す。すぐ公開する返信は書く。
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
