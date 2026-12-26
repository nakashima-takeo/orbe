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

  func testSplitRemotePreservesBoundariesAndHandlesCombiningMarks() {
    struct Case {
      let input: String
      let remote: String
      let branch: String
    }
    let validCases = [
      Case(input: "origin/main", remote: "origin", branch: "main"),
      Case(input: "origin/feat/sub", remote: "origin", branch: "feat/sub"),
      Case(input: "/foo/bar", remote: "foo", branch: "bar"),
      Case(input: "origin//a", remote: "origin", branch: "/a"),
      Case(input: "origin/\u{0301}feat", remote: "origin", branch: "\u{0301}feat"),
      Case(input: "origin/\u{0301}feat/sub", remote: "origin", branch: "\u{0301}feat/sub"),
      Case(input: "origin\u{0600}/feat", remote: "origin\u{0600}", branch: "feat"),
      Case(input: "origin\u{0600}/feat/sub", remote: "origin\u{0600}", branch: "feat/sub"),
    ]
    for item in validCases {
      let split = GitBranch.splitRemote(item.input)
      XCTAssertEqual(split?.remote, item.remote, item.input)
      XCTAssertEqual(split?.branch, item.branch, item.input)
    }

    for invalid in ["plain", "", "/", "/foo", "origin/"] {
      XCTAssertNil(GitBranch.splitRemote(invalid), invalid)
    }
  }
}
