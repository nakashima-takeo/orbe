import OrbeTestSupport
import XCTest

@testable import Orbe

/// レビューに積む返信のために作った未送信のレビューを、返信が通らなかったときに消すか残すか。
///
/// 壊れると何が起きるか: 前から在った未送信のレビューを消すと、利用者が積んだコメントごと消える（取り消せない）。届いたか分からない
/// 返信のために作ったレビューを消すと、届いていた返信も一緒に消える。届いていない返信のために作ったレビューを残すと、空の未送信の
/// レビューが GitHub に残り、すぐ公開する返信が拒まれ続ける（GitHub は、未送信のレビューが在る間、すぐ公開する返信を受けない）。
extension GitHubCLIReviewTests {
  /// 返信の書き込みを、標準出力 `stdout`・標準エラー `stderr`・終了コード `exit` で答える偽 `gh` にする。
  private func failReply(stdout: String = "", stderr: String, exit: String) throws {
    for (file, text) in [("reply", stdout), ("reply.stderr", stderr), ("reply.exit", exit)] {
      try serve(file, text)
    }
  }

  /// 返信が届いていないと確実に言える失敗（GitHub が要求を拒んだ・接続を確立できなかった）では、返信のために作ったレビューを消す。
  func testACreatedReviewIsDiscardedWhenTheReplySurelyDidNotLand() throws {
    let failures = [
      ("HTTP 4xx", "gh: Resource not accessible by integration (HTTP 403)\n"),
      ("接続を確立できない", "error connecting to api.github.com\n"),
    ]
    for (kind, stderr) in failures {
      try failReply(stderr: stderr, exit: "1")
      XCTAssertNil(reply("T1", "b", pendingReview: nil)?.pendingReview, kind)
      XCTAssertEqual(calls().suffix(3), ["create", "reply", "deleteReview"], kind)
      XCTAssertEqual(
        try call(calls().count).variables["review"] as? String, "create-id",
        "\(kind): 消すレビューは作ったレビュー")
    }
  }

  /// 作ったレビューを消すのが通らなければ、返信の結果は「通らなかった」のままで、書き込みの後の未送信のレビューとしては作ったレビューを返す。
  func testACreatedReviewThatCannotBeDiscardedIsStillAnswered() throws {
    try failReply(stderr: "gh: Resource not accessible by integration (HTTP 403)\n", exit: "1")
    try serve("deleteReview.exit", "1")

    XCTAssertEqual(
      reply("T1", "b", pendingReview: nil),
      GitHubReplyResult(
        pendingReview: "create-id",
        outcome: .failed(.reason("gh: Resource not accessible by integration (HTTP 403)"))))
    XCTAssertEqual(calls(), ["create", "reply", "deleteReview"])
  }

  /// 返信が届いたか分からない失敗では、返信のために作ったレビューを消さずに返す。届いたか分からない失敗は次の六つ。接続の切断。HTTP 5xx。
  /// GraphQL のエラーがあっても書き込みの値が返ったとき。種類（`type`）の無い GraphQL のエラー（GitHub 内部の時間切れなど）。
  /// gh が終了コード 0 で終わったのに答えが読めないとき。時間切れ。
  func testACreatedReviewIsKeptWhenTheReplyMayHaveLanded() throws {
    let failures = [
      (
        "接続の切断", "",
        "Post \"https://api.github.com/graphql\": read tcp 10.0.0.2:50000->140.82.112.6:443: "
          + "read: connection reset by peer\n", "1"
      ),
      ("HTTP 5xx", "", "gh: HTTP 502: Bad Gateway (https://api.github.com/graphql)\n", "1"),
      (
        "GraphQL のエラーがあっても書き込みの値が返った",
        #"{"data":{"m":{"comment":{"id":"C9"}}},"errors":[{"type":"FORBIDDEN","message":"x"}]}"#,
        "gh: x\n", "1"
      ),
      (
        "種類の無い GraphQL のエラー（GitHub 内部の時間切れ）",
        #"{"data":null,"errors":[{"message":"Something went wrong while executing your query. "#
          + #"This may be the result of a timeout"}]}"#,
        "gh: Something went wrong while executing your query. This may be the result of a timeout\n",
        "1"
      ),
      ("答えが読めない", #"{"data":{"m":null}}"#, "", "0"),
    ]
    for (kind, stdout, stderr, exit) in failures {
      try failReply(stdout: stdout, stderr: stderr, exit: exit)
      XCTAssertEqual(reply("T1", "b", pendingReview: nil)?.pendingReview, "create-id", kind)
      XCTAssertEqual(calls().suffix(2), ["create", "reply"], kind)
    }

    try failReply(stderr: "", exit: "0")
    try serve("reply.gate", "")
    let clock = ManualClock()
    var result: GitHubReplyResult?
    GitHubCLI(clock: clock.waits).reply(
      GitHubReply(thread: "T1", body: "b", delivery: .toPendingReview, resolve: false),
      pullRequest: "PR_1", pendingReview: nil, reviewedCommit: "seen"
    ) { result = $0 }
    let k = failures.count + 1
    XCTAssertTrue(awaitGate("reply", k), "前提: 返信が gh の中で止まっている")
    let deadline = try XCTUnwrap(
      clock.awaitSleeper(where: { $0.deadline != nil })?.deadline, "返信は上限の期限で眠る")
    clock.advance(to: deadline)
    pumpMain(until: { result != nil }, "返信が返る")
    XCTAssertEqual(
      result, GitHubReplyResult(pendingReview: "create-id", outcome: .failed(.timedOut)))
    XCTAssertEqual(calls().suffix(2), ["create", "reply"], "時間切れ")
  }

  /// 返信の前から在った未送信のレビューは、返信が届いていないと確実に言えても消さない。
  func testAPendingReviewFromBeforeTheReplyIsNeverDiscarded() throws {
    try failReply(
      stdout: #"{"data":{"m":null},"errors":[{"type":"NOT_FOUND"}]}"#,
      stderr: "gh: Could not resolve to a node\n", exit: "1")

    XCTAssertEqual(reply("T1", "b", pendingReview: "R1")?.pendingReview, "R1")
    XCTAssertEqual(calls(), ["reply"])
  }

  /// gh にデバッグログを出させる環境変数（`GH_DEBUG`・`DEBUG`）が Orbe に設定されていても、gh には渡さない——渡すと、標準エラーに
  /// 要求の本文が混ざり、返信の本文の文字列（`dial tcp` など）が「届いていないと確実」の判定に当たって、届いた返信がレビューごと消されうる。
  func testGhIsNotToldToPrintItsDebugLog() throws {
    let names = ["GH_DEBUG", "DEBUG"]
    let previous = names.map { ProcessInfo.processInfo.environment[$0] }
    for name in names { setenv(name, "1", 1) }
    defer {
      for (name, value) in zip(names, previous) {
        if let value { setenv(name, value, 1) } else { unsetenv(name) }
      }
    }

    XCTAssertEqual(reply("T1", "b", pendingReview: "R1")?.outcome, .passed)
    XCTAssertEqual(
      try String(contentsOf: dir.appendingPathComponent("env.1"), encoding: .utf8), "\n\n")
  }
}
