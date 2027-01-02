import OrbeTestSupport
import XCTest

@testable import Orbe

extension ScmPanelTests {
  func testTheStagedLineCountsFollowTheStagedContentAndGoWithIt() throws {
    show(until: { $0.opening?.repo != nil }, "パネル")
    try repo.write("a.txt", "one\ntwo\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    pumpMain(
      until: { self.panel.stagedLines?.counts == GitLineCounts(added: 1, deleted: 0) },
      "ステージした行数")

    try repo.write("a.txt", "one\ntwo\nthree\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    pumpMain(
      until: { self.panel.stagedLines?.counts == GitLineCounts(added: 2, deleted: 0) },
      "同じパスをステージし直した行数")

    XCTAssertTrue(repo.git(["reset", "-q"]).isSuccess)
    pumpMain(until: { self.panel.stagedLines == nil }, "ステージを全部解くと持たない")
  }
}
