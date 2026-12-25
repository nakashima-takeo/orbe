import XCTest

@testable import Orbe

extension GitHubCLIReviewTests {
  func testOnlyOwnCommentsCanBeEditedAndDeleted() throws {
    try serve("first", firstPage(threads([thread("T")], next: nil)))

    let comments = try XCTUnwrap(read()).get().threads[0].comments

    XCTAssertEqual(comments.map(\.canEdit), [true, false])
    XCTAssertEqual(comments.map(\.canDelete), [true, false])
  }

  func testUpdatingAndDeletingNameTheCommentOnly() throws {
    XCTAssertEqual(
      write(.updateComment("C1", body: "直した本文\n2 行目"), pendingReview: "R1"),
      GitHubReviewWriteResult(pendingReview: "R1", failure: nil))
    XCTAssertEqual(
      write(.deleteComment("C1"), pendingReview: "R1"),
      GitHubReviewWriteResult(pendingReview: "R1", failure: nil))

    XCTAssertEqual(calls(), ["update", "delete"])
    let update = try call(1)
    XCTAssertEqual(update.argv, ["api", "graphql", "--hostname", "github.com", "--input", "-"])
    XCTAssertEqual(update.variables["comment"] as? String, "C1")
    XCTAssertEqual(update.variables["body"] as? String, "直した本文\n2 行目")
    XCTAssertEqual(try call(2).variables as? [String: String], ["comment": "C1"])
  }

  func testADeletionSucceedsWhenEitherIdentifierComesBack() throws {
    try serve(
      "delete.1",
      #"{"data":{"m":{"pullRequestReviewComment":null,"pullRequestReview":{"id":"R1"}}}}"#)
    try serve(
      "delete.2", #"{"data":{"m":{"pullRequestReviewComment":null,"pullRequestReview":null}}}"#)

    XCTAssertNil(write(.deleteComment("C1"), pendingReview: "R1")?.failure)
    XCTAssertEqual(write(.deleteComment("C1"), pendingReview: "R1")?.failure, .reason(""))
  }
}
