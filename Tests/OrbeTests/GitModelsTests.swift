import XCTest

@testable import Orbe

final class GitModelsTests: OrbeTestCase {

  func testLocalNameFromRemotePreservesBoundariesAndHandlesCombiningMarks() {
    XCTAssertEqual(GitBranch.localName(fromRemote: "origin/main"), "main")
    XCTAssertEqual(GitBranch.localName(fromRemote: "origin/feat/sub"), "feat/sub")
    XCTAssertEqual(GitBranch.localName(fromRemote: "plain"), "plain")
    XCTAssertEqual(GitBranch.localName(fromRemote: ""), "")
    XCTAssertEqual(GitBranch.localName(fromRemote: "/"), "/")
    XCTAssertEqual(GitBranch.localName(fromRemote: "/foo"), "/foo")
    XCTAssertEqual(GitBranch.localName(fromRemote: "/foo/bar"), "bar")
    XCTAssertEqual(GitBranch.localName(fromRemote: "origin/"), "origin/")
    XCTAssertEqual(GitBranch.localName(fromRemote: "origin//a"), "/a")

    XCTAssertEqual(GitBranch.localName(fromRemote: "origin/\u{0301}feat"), "\u{0301}feat")
    XCTAssertEqual(GitBranch.localName(fromRemote: "origin/\u{0301}feat/sub"), "\u{0301}feat/sub")
    XCTAssertEqual(GitBranch.localName(fromRemote: "origin\u{0600}/feat"), "feat")
    XCTAssertEqual(GitBranch.localName(fromRemote: "origin\u{0600}/feat/sub"), "feat/sub")
  }
}
