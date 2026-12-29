import XCTest

@testable import Orbe

extension GitWorktreeCleanIntegrationTests {

  func testUnmergedCountIsTheMinAcrossEveryTarget() throws {
    XCTAssertTrue(git(["checkout", "-q", "-b", "develop", "main"]).isSuccess)
    XCTAssertTrue(git(["checkout", "-q", "-b", "feat/multi", "main"]).isSuccess)
    try write("a.txt", "1")
    XCTAssertTrue(git(["add", "-A"]).isSuccess)
    XCTAssertTrue(git(["commit", "-qm", "a1"]).isSuccess)
    let first = git(["rev-parse", "HEAD"]).stdoutText
      .trimmingCharacters(in: .whitespacesAndNewlines)
    try write("b.txt", "1")
    XCTAssertTrue(git(["add", "-A"]).isSuccess)
    XCTAssertTrue(git(["commit", "-qm", "b1"]).isSuccess)
    XCTAssertTrue(git(["checkout", "-q", "develop"]).isSuccess)
    XCTAssertTrue(git(["cherry-pick", first]).isSuccess)
    XCTAssertTrue(git(["checkout", "-q", "main"]).isSuccess)
    try addOrigin(pushing: ["main", "develop"])

    XCTAssertEqual(plusCount(cherrying: "main", "feat/multi"), 2, "前提: 既定側は 2 件が未適用")
    XCTAssertEqual(
      plusCount(cherrying: "origin/develop", "feat/multi"), 1,
      "前提: develop は a1 を取り込み済みなので未適用は 1 件")

    XCTAssertEqual(
      try containment("feat/multi", targets: ["main", "origin/develop"]), .unmerged(count: 1),
      "比較先ごとに違う数のうち最小を名乗る（既定側の 2 ではない）")
  }

  func testUnprovableSquashCheckYieldsNilRatherThanUnmerged() throws {
    XCTAssertTrue(git(["checkout", "-q", "--orphan", "feat/orphan"]).isSuccess)
    try write("o.txt", "1")
    XCTAssertTrue(git(["add", "-A"]).isSuccess)
    XCTAssertTrue(git(["commit", "-qm", "o1"]).isSuccess)
    XCTAssertTrue(git(["checkout", "-q", "-f", "main"]).isSuccess)
    try addOrigin(pushing: ["main"])

    XCTAssertEqual(
      plusCount(cherrying: "main", "feat/orphan"), 1,
      "前提: 第1段の cherry は共通祖先が無くても成立する（左右の対称差）")
    XCTAssertFalse(
      git(["merge-base", "main", "feat/orphan"]).isSuccess,
      "前提: 第2段の merge-base は共通祖先が無いので落ちる")

    XCTAssertNil(
      try containment("feat/orphan", targets: ["main"]),
      "確かめられなかった第2段を「未取り込み」と断定しない")
  }

  private func plusCount(cherrying upstream: String, _ head: String) -> Int {
    git(["cherry", upstream, head]).stdoutText.split(separator: "\n")
      .filter { $0.hasPrefix("+") }.count
  }

}
