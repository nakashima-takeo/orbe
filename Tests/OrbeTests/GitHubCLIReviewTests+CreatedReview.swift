import OrbeTestSupport
import XCTest

@testable import Orbe

extension GitHubCLIReviewTests {
  private func failReply(stdout: String = "", stderr: String, exit: String) throws {
    for (file, text) in [("reply", stdout), ("reply.stderr", stderr), ("reply.exit", exit)] {
      try serve(file, text)
    }
  }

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

  func testAPendingReviewFromBeforeTheReplyIsNeverDiscarded() throws {
    try failReply(
      stdout: #"{"data":{"m":null},"errors":[{"type":"NOT_FOUND"}]}"#,
      stderr: "gh: Could not resolve to a node\n", exit: "1")

    XCTAssertEqual(reply("T1", "b", pendingReview: "R1")?.pendingReview, "R1")
    XCTAssertEqual(calls(), ["reply"])
  }

  func testGhIsNotToldToPrintItsDebugLog() throws {
    TestEnvironment.set(["GH_DEBUG": "1", "DEBUG": "1"])

    XCTAssertEqual(reply("T1", "b", pendingReview: "R1")?.outcome, .passed)
    XCTAssertEqual(
      try String(contentsOf: dir.appendingPathComponent("env.1"), encoding: .utf8), "\n\n")
  }
}
