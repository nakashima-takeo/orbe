import XCTest

@testable import Orbe

/// すぐ公開する返信（`GitHubCLI.reply` の届け方 `.published`）。偽 `gh` の応答は、本物の GitHub で確かめた応答の形。
///
/// 壊れると何が起きるか: すぐ公開したつもりの返信が、別のコメントに付く・本文が argv に出る。未送信のレビューが在るのに
/// 通ったと答える、または競合を「通らなかった」と答えて、利用者を「レビューに追加」へ誘導できない。解決だけの失敗を返信の
/// 失敗と取り違え、同じ返信を二重に書かせる。問い合わせが失敗すると未送信のレビューを忘れ、次の書き込みがそのレビューを名指しできない。
extension GitHubCLIReviewTests {
  func publish(
    _ thread: String = "T1", _ body: String = "b", resolve: Bool = false,
    pendingReview: String? = nil
  ) -> GitHubReplyResult? {
    var result: GitHubReplyResult?
    let done = expectation(description: "reply")
    GitHubCLI().reply(
      GitHubReply(thread: thread, body: body, delivery: .published, resolve: resolve),
      pullRequest: "PR_1", pendingReview: pendingReview, reviewedCommit: "seen"
    ) {
      result = $0
      done.fulfill()
    }
    wait(for: [done], timeout: 30)
    return result
  }

  /// 書く直前の問い合わせの応答（スレッドの最初のコメント・PR の番号・自分の未送信のレビュー・リポジトリの正式名）。
  func replyTarget(pendingReview: String? = nil) -> String {
    let reviews = pendingReview.map { #"{"id":"\#($0)"}"# } ?? ""
    return #"{"data":{"node":{"comments":{"nodes":[{"fullDatabaseId":"4766772541"}]},"#
      + #""pullRequest":{"number":538,"reviews":{"nodes":[\#(reviews)]}},"#
      + #""repository":{"nameWithOwner":"owner/repo"}}}}"#
  }

  /// n 回目の呼び出しの argv（標準入力が GraphQL の要求でない呼び出しも読める）。
  func argv(_ n: Int) throws -> [String] {
    try String(contentsOf: dir.appendingPathComponent("argv.\(n)"), encoding: .utf8)
      .split(separator: "\n", omittingEmptySubsequences: false).dropLast().map(String.init)
  }

  /// REST の返信が通ったときの応答（作ったコメント）。
  static let createdReply = #"{"id":4766775254,"in_reply_to_id":4766772541,"body":"b"}"#

  /// 宛先を書く直前に問い合わせ、REST でそのスレッドの最初のコメントへ返信する。本文は argv に載せず標準入力の JSON で渡し、
  /// 未送信のレビューを作らない。
  func testAPublishedReplyGoesToTheThreadsFirstCommentThroughREST() throws {
    try serve("target", replyTarget())
    try serve("rest", Self.createdReply)
    let body = "1 行目\n@path -F body=x 👍🏽"

    XCTAssertEqual(publish("T1", body), GitHubReplyResult(pendingReview: nil, outcome: .passed))

    XCTAssertEqual(calls(), ["target", "rest"])
    XCTAssertTrue(try argv(1).contains("thread=T1"), "宛先は頼んだスレッドで問い合わせる")
    XCTAssertEqual(
      try argv(2),
      [
        "api", "--hostname", "github.com", "-X", "POST",
        "repos/owner/repo/pulls/538/comments/4766772541/replies", "--input", "-",
      ])
    let input = try Data(contentsOf: dir.appendingPathComponent("in.2"))
    XCTAssertEqual(
      try JSONSerialization.jsonObject(with: input) as? [String: String], ["body": body])
  }

  /// 問い合わせで自分の未送信のレビューが在ると分かれば、何も書かずに競合を返し、そのレビューを答える。
  func testAPendingReviewFoundBeforeWritingIsAConflictWithNothingWritten() throws {
    try serve("target", replyTarget(pendingReview: "PRR_9"))

    XCTAssertEqual(
      publish(resolve: true),
      GitHubReplyResult(pendingReview: "PRR_9", outcome: .pendingReviewExists))
    XCTAssertEqual(calls(), ["target"])
  }

  /// 問い合わせの後に作られた未送信のレビューを理由に GitHub が返信を拒否したら、競合。ほかの理由の拒否は、同じ HTTP 422
  /// でも gh のエラー文の要点を持つ「通らなかった」。どちらも解決を送らない。
  func testOnlyARejectionForAPendingReviewIsAConflict() throws {
    try serve("target", replyTarget())
    try serve(
      "rest.1",
      #"{"message":"Validation Failed","errors":[{"resource":"PullRequestReview","#
        + #""code":"custom","field":"user_id","#
        + #""message":"user_id can only have one pending review per pull request"}],"status":"422"}"#
    )
    try serve(
      "rest.2",
      #"{"message":"Validation Failed","errors":[{"resource":"PullRequestReviewComment","#
        + #""code":"custom","field":"body","message":"body is too long"}],"status":"422"}"#)
    try serve("rest.stderr", "gh: Validation Failed (HTTP 422)\n")
    try serve("rest.exit", "1")

    XCTAssertEqual(
      publish(resolve: true), GitHubReplyResult(pendingReview: nil, outcome: .pendingReviewExists))
    XCTAssertEqual(
      publish(resolve: true),
      GitHubReplyResult(
        pendingReview: nil, outcome: .failed(.reason("gh: Validation Failed (HTTP 422)"))))
    XCTAssertEqual(calls(), ["target", "rest", "target", "rest"])
  }

  /// 解決を伴う返信は、返信が通った後にそのスレッドを解決する。解決だけが通らなければ「返信は通り、解決だけ通らなかった」。
  func testAPublishedReplyThenResolveTellsAResolveOnlyFailure() throws {
    try serve("target", replyTarget())
    try serve("rest", Self.createdReply)

    XCTAssertEqual(publish("T1", resolve: true)?.outcome, .passed)
    XCTAssertEqual(calls(), ["target", "rest", "resolve"])
    XCTAssertEqual(try call(3).variables["thread"] as? String, "T1")

    try serve("resolve.exit", "1")
    guard case .repliedOnly = publish("T1", resolve: true)?.outcome else {
      return XCTFail("解決だけが通らず、返信が通ったことは分かる")
    }
  }

  /// 書く直前の問い合わせが通らなければ、何も書かずに「通らなかった」を返す。未送信のレビューは、頼まれたときに渡された
  /// ものをそのまま答える（忘れない）。
  func testAFailedLookupWritesNothing() throws {
    try serve("target.stderr", "error connecting to api.github.com\n")
    try serve("target.exit", "1")

    XCTAssertEqual(
      publish(pendingReview: "R1"),
      GitHubReplyResult(pendingReview: "R1", outcome: .failed(.unreachable)))
    XCTAssertEqual(calls(), ["target"])
  }
}
