import XCTest

@testable import Orbe

final class GitModelsTests: OrbeTestCase {

  func testOriginLocalNamePreservesBoundariesAndHandlesCombiningMarks() {
    XCTAssertEqual(GitRemoteBranchRef.originLocalName("origin/main"), "main")
    XCTAssertEqual(GitRemoteBranchRef.originLocalName("origin/feat/sub"), "feat/sub")
    XCTAssertEqual(GitRemoteBranchRef.originLocalName("origin/feat/HEAD"), "feat/HEAD")
    XCTAssertEqual(GitRemoteBranchRef.originLocalName("plain"), "plain")
    XCTAssertEqual(GitRemoteBranchRef.originLocalName(""), "")
    XCTAssertEqual(GitRemoteBranchRef.originLocalName("/"), "/")
    XCTAssertEqual(GitRemoteBranchRef.originLocalName("/foo"), "/foo")
    XCTAssertEqual(GitRemoteBranchRef.originLocalName("origin/"), "origin/")
    XCTAssertEqual(GitRemoteBranchRef.originLocalName("origin//a"), "/a")
    XCTAssertEqual(GitRemoteBranchRef.originLocalName("other/main"), "other/main")

    XCTAssertEqual(GitRemoteBranchRef.originLocalName("origin/\u{0301}feat"), "\u{0301}feat")
    XCTAssertEqual(
      GitRemoteBranchRef.originLocalName("origin/\u{0301}feat/sub"), "\u{0301}feat/sub")
    XCTAssertEqual(
      GitRemoteBranchRef.originLocalName("origin\u{0600}/feat"), "origin\u{0600}/feat")
    XCTAssertEqual(
      GitRemoteBranchRef.originLocalName("origin\u{0301}/feat"), "origin\u{0301}/feat")
  }

  func testMatchingSplitsLongestRemoteAndHandlesCombiningMarks() {
    struct Case {
      let input: String
      let remotes: [String]
      let remote: String
      let branch: String
    }
    let validCases = [
      Case(input: "origin/main", remotes: ["origin"], remote: "origin", branch: "main"),
      Case(input: "origin/feat/sub", remotes: ["origin"], remote: "origin", branch: "feat/sub"),
      Case(input: "origin//a", remotes: ["origin"], remote: "origin", branch: "/a"),
      Case(
        input: "team/fork/feat", remotes: ["team", "team/fork"], remote: "team/fork",
        branch: "feat"),
      Case(
        input: "team/fork/feat", remotes: ["team/fork", "team"], remote: "team/fork",
        branch: "feat"),
      Case(
        input: "team/upstream/release/HEAD", remotes: ["team", "team/upstream"],
        remote: "team/upstream", branch: "release/HEAD"),
      Case(
        input: "team/upstream/\u{0301}feat", remotes: ["team", "team/upstream"],
        remote: "team/upstream", branch: "\u{0301}feat"),
      Case(
        input: "team/upstream\u{0600}/feat", remotes: ["team/upstream", "team/upstream\u{0600}"],
        remote: "team/upstream\u{0600}", branch: "feat"),
      Case(
        input: "origin/\u{0301}feat", remotes: ["origin"], remote: "origin", branch: "\u{0301}feat"
      ),
      Case(
        input: "origin/\u{0301}feat/sub", remotes: ["origin"], remote: "origin",
        branch: "\u{0301}feat/sub"),
      Case(
        input: "origin\u{0600}/feat", remotes: ["origin", "origin\u{0600}"],
        remote: "origin\u{0600}", branch: "feat"),
      Case(
        input: "origin\u{0600}/feat/sub", remotes: ["origin", "origin\u{0600}"],
        remote: "origin\u{0600}", branch: "feat/sub"),
      Case(
        input: "origin\u{0600}/\u{0301}feat", remotes: ["origin", "origin\u{0600}"],
        remote: "origin\u{0600}", branch: "\u{0301}feat"),
    ]
    for item in validCases {
      let matched = GitRemoteBranchRef.matching(item.input, in: item.remotes)
      XCTAssertEqual(matched?.remote, item.remote, item.input)
      XCTAssertEqual(matched?.branch, item.branch, item.input)
    }

    for invalid in [
      "plain", "", "/", "/foo", "origin/", "team/upstream/", "unknown/feat",
      "origin\u{0301}/feat",
    ] {
      XCTAssertNil(
        GitRemoteBranchRef.matching(invalid, in: ["origin", "team/upstream", ""]), invalid)
    }
    XCTAssertNil(GitRemoteBranchRef.matching("origin/main", in: []))
  }

  func testDroppingPrefixMatchesOnUTF8BoundaryAcrossCombiningMarks() {
    XCTAssertEqual(
      GitRemoteBranchRef.droppingPrefix("refs/remotes/", from: "refs/remotes/origin/main"),
      "origin/main")
    XCTAssertEqual(
      GitRemoteBranchRef.droppingPrefix("refs/remotes/", from: "refs/remotes/\u{0301}origin/main"),
      "\u{0301}origin/main")
    XCTAssertEqual(
      GitRemoteBranchRef.droppingPrefix(
        "refs/remotes/origin/", from: "refs/remotes/origin/\u{0301}main"),
      "\u{0301}main")
    XCTAssertEqual(
      GitRemoteBranchRef.droppingPrefix("origin\u{0600}/", from: "origin\u{0600}/feat"), "feat")
    XCTAssertEqual(GitRemoteBranchRef.droppingPrefix("origin/", from: "origin/"), "")
    XCTAssertNil(GitRemoteBranchRef.droppingPrefix("origin/", from: "origin\u{0301}/feat"))
    XCTAssertNil(GitRemoteBranchRef.droppingPrefix("origin/", from: "origin\u{0600}/feat"))
    XCTAssertNil(GitRemoteBranchRef.droppingPrefix("refs/remotes/", from: "refs/heads/main"))
  }
}
