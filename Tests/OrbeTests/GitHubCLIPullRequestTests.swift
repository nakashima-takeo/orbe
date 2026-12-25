import OrbeTestSupport
import XCTest

@testable import Orbe

final class GitHubCLIPullRequestTests: OrbeTestCase {
  private var dir: URL!
  private let id = GitHubItemID(repo: "o/2048", number: 7)!

  override func setUpWithError() throws {
    dir = TestScratch.caseDir.appendingPathComponent("orbe-gh-pr-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let script = """
      #!/bin/sh
      D="\(dir.path)"
      query=""; after=""; paths=""
      while [ $# -gt 0 ]; do
        case "$1" in
          -f|-F)
            case "$2" in
              query=*) query="${2#query=}" ;;
              after=*) after="${2#after=}" ;;
              p[0-9]*=*) paths="$paths${2#*=}
      " ;;
            esac
            shift ;;
        esac
        shift
      done
      case "$query" in
        mutation*) kind=viewed ;;
        *'files(first:100,after'*) kind="files-$after" ;;
        *'commits(first:100,after'*) kind="commits-$after" ;;
        *) kind=first ;;
      esac
      echo "$kind $query" >> "$D/calls.log"
      n=$(( $(cat "$D/$kind.count" 2>/dev/null || echo 0) + 1 ))
      echo "$n" > "$D/$kind.count"
      if [ "$kind" = viewed ]; then
        printf '{"data":{'
        i=0; failed=0
        printf '%s' "$paths" | while IFS= read -r p; do
          [ "$i" -gt 0 ] && printf ','
          if grep -qxF "$p" "$D/reject" 2>/dev/null; then printf '"f%d":null' "$i"
          else printf '"f%d":{"clientMutationId":null}' "$i"; fi
          i=$((i + 1))
        done
        printf '}}'
        printf '%s' "$paths" | grep -qxF -f "$D/reject" 2>/dev/null || exit 0
        echo "gh: Path is not part of the pull request" >&2
        exit 1
      fi
      f="$D/$kind"; [ -e "$f.$n" ] && f="$f.$n"
      [ -e "$f" ] && cat "$f"
      [ -e "$f.stderr" ] && cat "$f.stderr" >&2
      [ -e "$f.exit" ] && exit "$(cat "$f.exit")"
      exit 0
      """
    let gh = dir.appendingPathComponent("gh").path
    try script.write(toFile: gh, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gh)
    let path = dir.path
    ShellPATH.shared = ShellPATH(probe: { "\(path):/usr/bin:/bin" })
  }

  private func serve(_ kind: String, _ text: String) throws {
    try text.write(to: dir.appendingPathComponent(kind), atomically: true, encoding: .utf8)
  }

  private func calls(_ kind: String) -> Int {
    let text = (try? String(contentsOf: dir.appendingPathComponent("calls.log"), encoding: .utf8))
    return text?.split(separator: "\n").filter { $0.hasPrefix(kind + " ") }.count ?? 0
  }

  private func page(_ nodes: [String], next cursor: String?) -> String {
    #"{"nodes":[\#(nodes.joined(separator: ","))],"pageInfo":{"hasNextPage":\#(cursor != nil),"#
      + #""endCursor":"\#(cursor ?? "end")"}}"#
  }

  private func commit(
    _ oid: String, author: String = #"{"name":"N","user":{"login":"me"}}"#,
    parentsCount: Int? = nil
  ) -> String {
    let parents = parentsCount.map { #","parents":{"totalCount":\#($0)}"# } ?? ""
    return #"{"commit":{"oid":"\#(oid)","messageHeadline":"m \#(oid)","#
      + #""authoredDate":"2026-11-30T10:00:00Z","author":\#(author)\#(parents)}}"#
  }

  private func file(
    _ path: String, _ change: String = "MODIFIED", _ viewed: String = "UNVIEWED",
    lines: (Int, Int) = (0, 0)
  ) -> String {
    #"{"path":"\#(path)","changeType":"\#(change)","viewerViewedState":"\#(viewed)","#
      + #""additions":\#(lines.0),"deletions":\#(lines.1)}"#
  }

  private func firstPage(
    head: String = "h1", commits: String, files: String, author: String = #"{"login":"me"}"#,
    commitCount: Int = 1
  ) -> String {
    let counted = #"{"totalCount":\#(commitCount),"# + commits.dropFirst()
    return #"{"data":{"repository":{"pullRequest":{"id":"PR_1","number":7,"title":"t","#
      + #""url":"https://github.com/o/2048/pull/7","isDraft":true,"state":"OPEN","body":"b","#
      + #""author":\#(author),"baseRefName":"main","headRefName":"feat","baseRefOid":"b1","#
      + #""headRefOid":"\#(head)","additions":312,"deletions":148,"commits":\#(counted),"#
      + #""files":\#(files)}}}}"#
  }

  private func nextPage(head: String = "h1", _ connection: String, _ page: String) -> String {
    #"{"data":{"repository":{"pullRequest":{"baseRefOid":"b1","headRefOid":"\#(head)","#
      + #""\#(connection)":\#(page)}}}}"#
  }

  private func read() -> Result<GitHubPullRequestContent, GitHubFailure>? {
    var result: Result<GitHubPullRequestContent, GitHubFailure>?
    let done = expectation(description: "pullRequestContent")
    GitHubCLI().pullRequestContent(id) {
      result = $0
      done.fulfill()
    }
    wait(for: [done], timeout: 30)
    return result
  }

  func testEveryPageIsReadIntoOneContent() throws {
    try serve(
      "first",
      firstPage(
        commits: page(
          [commit("c1"), commit("c1b", author: #"{"name":"Bot","user":null}"#)], next: "C1"),
        files: page(
          [file("a", "ADDED", "VIEWED", lines: (72, 0)), file("b", "RENAMED", "DISMISSED")],
          next: "F1"),
        author: "null", commitCount: 300))
    try serve("commits-C1", nextPage("commits", page([commit("c2")], next: "C2")))
    try serve("commits-C2", nextPage("commits", page([commit("c3")], next: nil)))
    try serve(
      "files-F1",
      nextPage(
        "files", page([file("c", "CHANGED", lines: (6, 2)), file("d", "NEW_KIND")], next: nil)))

    let content = try XCTUnwrap(read()).get()

    XCTAssertEqual(content.nodeID, "PR_1")
    XCTAssertEqual(content.state, .open)
    XCTAssertTrue(content.isDraft)
    XCTAssertNil(content.author, "消えたアカウント")
    XCTAssertEqual(content.baseCommit, "b1")
    XCTAssertEqual(content.headCommit, "h1")
    XCTAssertEqual(content.commits.map(\.oid), ["c1", "c1b", "c2", "c3"])
    XCTAssertEqual(content.commitCount, 300, "GitHub が返さない古い側のコミットも総数に入る")
    XCTAssertEqual(content.commits.first?.headline, "m c1")
    XCTAssertEqual(content.commits.map(\.author), ["me", "Bot", "me", "me"], "アカウントが無ければ書かれた名前")
    XCTAssertEqual(
      content.commits.first?.authoredAt, try Date("2026-11-30T10:00:00Z", strategy: .iso8601))
    XCTAssertEqual(content.additions, 312)
    XCTAssertEqual(content.deletions, 148)
    XCTAssertEqual(
      content.files,
      [
        .init(path: "a", change: .added, isViewed: true, additions: 72),
        .init(path: "b", change: .renamed, isViewed: false),
        .init(path: "c", change: .typeChanged, isViewed: false, additions: 6, deletions: 2),
        .init(path: "d", change: .modified, isViewed: false),
      ])
  }

  func testValuesArePassedAsStringsToGitHubDotCom() throws {
    let read = GitHubPullRequestQuery.firstPageArguments(id)
    let write = GitHubViewedMutation.arguments(true, paths: ["@a", "2048"], pullRequest: "PR_1")
    let review = GitHubReviewQuery.firstPageArguments(id)
    let reviewPage = GitHubReviewQuery.nextPageArguments(id, after: "123")
    let results = GitHubResultsQuery.arguments(id)

    for (arguments, values) in [
      (read, ["owner=o", "name=2048"]), (write, ["pr=PR_1", "p0=@a", "p1=2048"]),
      (review, ["owner=o", "name=2048"]), (reviewPage, ["owner=o", "name=2048", "after=123"]),
      (results, ["owner=o", "name=2048"]),
    ] {
      XCTAssertEqual(Array(arguments.prefix(4)), ["api", "graphql", "--hostname", "github.com"])
      for value in values {
        let index = try XCTUnwrap(arguments.firstIndex(of: value), "\(value) を渡す")
        XCTAssertEqual(arguments[index - 1], "-f", "\(value) は文字列として渡す")
      }
    }
  }

  func testAPushBetweenPagesRereadsFromTheStart() throws {
    try serve(
      "first.1",
      firstPage(head: "h1", commits: page([commit("old")], next: "C1"), files: page([], next: nil)))
    try serve("commits-C1.1", nextPage(head: "h2", "commits", page([commit("new2")], next: nil)))
    try serve(
      "first.2",
      firstPage(head: "h2", commits: page([commit("new1")], next: "C1"), files: page([], next: nil))
    )
    try serve("commits-C1.2", nextPage(head: "h2", "commits", page([commit("new2")], next: nil)))

    let content = try XCTUnwrap(read()).get()

    XCTAssertEqual(content.headCommit, "h2")
    XCTAssertEqual(content.commits.map(\.oid), ["new1", "new2"])
    XCTAssertEqual(calls("first"), 2)
  }

  func testAPullRequestThatKeepsMovingFails() throws {
    try serve(
      "first",
      firstPage(head: "h1", commits: page([commit("c1")], next: "C1"), files: page([], next: nil)))
    try serve("commits-C1", nextPage(head: "h2", "commits", page([commit("c2")], next: nil)))

    XCTAssertEqual(read(), .failure(.reason("")))
    XCTAssertEqual(calls("first"), 2)
  }

  func testAFailedPageFailsTheWholeRead() throws {
    try serve(
      "first",
      firstPage(commits: page([commit("c1")], next: nil), files: page([file("a")], next: "F1")))
    try serve("files-F1.stderr", "error connecting to api.github.com\n")
    try serve("files-F1.exit", "1")

    XCTAssertEqual(read(), .failure(.unreachable))
  }

  func testCommitParentsDetermineIsMergeAndMissingParentsDefaultsFalse() throws {
    let firstQuery = GitHubPullRequestQuery.firstPageArguments(id).joined(separator: " ")
    let nextQuery = GitHubPullRequestQuery.nextPageArguments(
      id, connection: .commits, after: "C1"
    ).joined(separator: " ")
    XCTAssertTrue(firstQuery.contains("parents{totalCount}"))
    XCTAssertTrue(nextQuery.contains("parents{totalCount}"))

    try serve(
      "first",
      firstPage(
        commits: page(
          [
            commit("c_root", parentsCount: 0),
            commit("c_normal", parentsCount: 1),
            commit("c_merge", parentsCount: 2),
            commit("c_octopus", parentsCount: 3),
            commit("c_missing"),
          ], next: nil),
        files: page([], next: nil), commitCount: 5))

    let content = try XCTUnwrap(read()).get()
    XCTAssertEqual(
      content.commits.map(\.oid), ["c_root", "c_normal", "c_merge", "c_octopus", "c_missing"])
    XCTAssertEqual(content.commits.map(\.isMerge), [false, false, true, true, false])
  }

  private func setViewed(_ viewed: Bool, _ paths: Set<String>) -> GitHubViewedWrite? {
    var result: GitHubViewedWrite?
    let done = expectation(description: "setViewed")
    GitHubCLI().setViewed(viewed, paths: paths, pullRequest: "PR_1") {
      result = $0
      done.fulfill()
    }
    wait(for: [done], timeout: 30)
    return result
  }

  func testAPartlyFailedWriteTellsWhichPathsPassed() throws {
    try serve("reject", "b\n")

    XCTAssertEqual(
      setViewed(false, ["a", "b"]),
      GitHubViewedWrite(
        written: ["a"], failure: .reason("gh: Path is not part of the pull request")))
    let log = try String(contentsOf: dir.appendingPathComponent("calls.log"), encoding: .utf8)
    XCTAssertTrue(log.contains("unmarkFileAsViewed"))
    XCTAssertFalse(log.contains(" markFileAsViewed") || log.contains(":markFileAsViewed"))
  }

  func testManyPathsAreSplitAndStopAtTheFirstFailedQuery() throws {
    let paths = Set((0..<120).map { "p\($0)" })
    XCTAssertEqual(setViewed(true, paths), GitHubViewedWrite(written: paths, failure: nil))
    XCTAssertEqual(calls("viewed"), 3)

    try serve("reject", "p60\n")
    let partial = setViewed(true, paths)
    XCTAssertEqual(partial?.written, Set(paths.sorted().prefix(100)).subtracting(["p60"]))
    XCTAssertNotNil(partial?.failure)
    XCTAssertEqual(calls("viewed"), 5, "失敗した 2 回目の後の 3 回目は送らない")
  }
}
