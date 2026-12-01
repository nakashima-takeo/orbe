import XCTest

@testable import Orbe

/// コメントごとの「編集できるか・削除できるか」の読みと、コメントの本文の更新・削除の書き込み。
///
/// 壊れると何が起きるか: 人のコメントに「編集」「削除」が出る（リポジトリの管理者には、GitHub が人のコメントの更新・削除も
/// 許す）。本文の更新・削除が別のコメントを指す・未送信のレビューの名指しを失う。
extension GitHubCLIReviewTests {
  /// 編集と削除は、自分が書いたコメントだけに許す（GitHub が更新・削除を許しても、人のコメントは偽）。
  func testOnlyOwnCommentsCanBeEditedAndDeleted() throws {
    try serve("first", firstPage(threads([thread("T")], next: nil)))

    let comments = try XCTUnwrap(read()).get().threads[0].comments

    XCTAssertEqual(comments.map(\.canEdit), [true, false])
    XCTAssertEqual(comments.map(\.canDelete), [true, false])
  }

  /// 本文の更新と削除は、コメントだけを名指しし、未送信のレビューを変えない。本文は標準入力の JSON で渡す。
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

  /// 削除の答えは、消したコメントか、それが属したレビューのどちらかの ID が載れば通ったと読む。どちらも載らなければ失敗。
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
