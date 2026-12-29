import XCTest

@testable import Orbe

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

  func replyTarget(pendingReview: String? = nil) -> String {
    let reviews = pendingReview.map { #"{"id":"\#($0)"}"# } ?? ""
    return #"{"data":{"node":{"comments":{"nodes":[{"fullDatabaseId":"4766772541"}]},"#
      + #""pullRequest":{"number":538,"reviews":{"nodes":[\#(reviews)]}},"#
      + #""repository":{"nameWithOwner":"owner/repo"}}}}"#
  }

  static let createdReply = #"{"id":4766775254,"in_reply_to_id":4766772541,"body":"b"}"#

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

  func testAPendingReviewFoundBeforeWritingIsAConflictWithNothingWritten() throws {
    try serve("target", replyTarget(pendingReview: "PRR_9"))

    XCTAssertEqual(
      publish(resolve: true),
      GitHubReplyResult(pendingReview: "PRR_9", outcome: .pendingReviewExists))
    XCTAssertEqual(calls(), ["target"])
  }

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

  func testAFailedLookupWritesNothing() throws {
    try serve("target.stderr", "error connecting to api.github.com\n")
    try serve("target.exit", "1")

    XCTAssertEqual(
      publish(pendingReview: "R1"),
      GitHubReplyResult(pendingReview: "R1", outcome: .failed(.unreachable)))
    XCTAssertEqual(calls(), ["target"])
  }
}
