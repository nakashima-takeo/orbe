import OrbeTestSupport
import XCTest

@testable import Orbe

final class GitHubCLIReviewTests: OrbeTestCase {
  var dir: URL!
  let id = GitHubItemID(repo: "o/2048", number: 7)!

  override func setUpWithError() throws {
    dir = TestScratch.caseDir.appendingPathComponent("orbe-gh-review-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let script = """
      #!/bin/sh
      D="\(dir.path)"
      n=$(( $(cat "$D/count" 2>/dev/null || echo 0) + 1 ))
      echo "$n" > "$D/count"
      printf '%s\\n' "$@" > "$D/argv.$n"; printf '%s\\n' "${GH_DEBUG+GH_DEBUG}" "${DEBUG+DEBUG}" > "$D/env.$n"
      query=""; after=""; input=0; rest=0
      while [ $# -gt 0 ]; do
        case "$1" in
          -f|-F)
            case "$2" in
              query=*) query="${2#query=}" ;;
              after=*) after="${2#after=}" ;;
            esac
            shift ;;
          --input) input=1; shift ;;
          */replies) rest=1 ;;
        esac
        shift
      done
      if [ "$rest" = 1 ]; then cat > "$D/in.$n"; kind=rest
      elif [ "$input" = 1 ]; then
        cat > "$D/in.$n"
        case "$(cat "$D/in.$n")" in
          *addPullRequestReviewThreadReply*) kind=reply ;;
          *addPullRequestReviewThread*) kind=thread ;;
          *unresolveReviewThread*) kind=unresolve ;;
          *resolveReviewThread*) kind=resolve ;;
          *submitPullRequestReview*) kind=submit ;;
          *updatePullRequestReviewComment*) kind=update ;;
          *deletePullRequestReviewComment*) kind=delete ;; *deletePullRequestReview*) kind=deleteReview ;;
          *) kind=create ;;
        esac
      else
        case "$query" in
          *fullDatabaseId*) kind=target ;;
          *'reviewThreads(first:100,after'*) kind="threads-$after" ;;
          *) kind=first ;;
        esac
      fi
      echo "$kind" >> "$D/calls.log"
      k=$(( $(cat "$D/$kind.count" 2>/dev/null || echo 0) + 1 ))
      echo "$k" > "$D/$kind.count"
      f="$D/$kind"; [ -e "$f.$k" ] && f="$f.$k"
      if [ -e "$D/$kind.gate" ]; then
        : > "$D/$kind.waiting.$k"
        while [ ! -e "$D/$kind.open.$k" ] && [ -d "$D" ]; do sleep 0.05; done
      fi
      if [ -e "$f" ]; then cat "$f"; else printf '{"data":{"m":{"x":{"id":"%s-id"}}}}' "$kind"; fi
      [ -e "$D/$kind.stderr" ] && cat "$D/$kind.stderr" >&2
      [ -e "$D/$kind.exit" ] && exit "$(cat "$D/$kind.exit")"
      exit 0
      """
    let gh = dir.appendingPathComponent("gh").path
    try script.write(toFile: gh, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gh)
    let path = dir.path
    ShellPATH.shared = ShellPATH(probe: { "\(path):/usr/bin:/bin" })
  }

  func serve(_ kind: String, _ text: String) throws {
    try text.write(to: dir.appendingPathComponent(kind), atomically: true, encoding: .utf8)
  }

  func calls() -> [String] {
    let text = try? String(contentsOf: dir.appendingPathComponent("calls.log"), encoding: .utf8)
    return text?.split(separator: "\n").map(String.init) ?? []
  }

  func argv(_ n: Int) throws -> [String] {
    try String(contentsOf: dir.appendingPathComponent("argv.\(n)"), encoding: .utf8)
      .split(separator: "\n", omittingEmptySubsequences: false).dropLast().map(String.init)
  }

  func call(_ n: Int) throws -> (argv: [String], variables: [String: Any]) {
    let argv = try argv(n)
    let input = try Data(contentsOf: dir.appendingPathComponent("in.\(n)"))
    let request = try XCTUnwrap(JSONSerialization.jsonObject(with: input) as? [String: Any])
    return (argv, try XCTUnwrap(request["variables"] as? [String: Any]))
  }

  func awaitGate(_ kind: String, _ k: Int) -> Bool {
    let waiting = dir.appendingPathComponent("\(kind).waiting.\(k)").path
    return waitUntil(10) { FileManager.default.fileExists(atPath: waiting) }
  }

  func read() -> Result<GitHubPullRequestReview, GitHubFailure>? {
    var result: Result<GitHubPullRequestReview, GitHubFailure>?
    let done = expectation(description: "pullRequestReview")
    GitHubCLI().pullRequestReview(id) {
      result = $0
      done.fulfill()
    }
    wait(for: [done], timeout: 30)
    return result
  }

  func testEveryThreadPageIsReadWithThePendingReview() throws {
    let first = (0..<100).map { thread("T\($0)") }
    try serve("first", firstPage(threads(first, next: "P1")))
    try serve(
      "threads-P1",
      nextPage(
        threads(
          [
            thread("F", subject: "FILE"), thread("O", line: "null", side: "LEFT"),
            thread("K", line: "5", outdated: true),
          ], next: nil)))

    let review = try XCTUnwrap(read()).get()

    XCTAssertTrue(review.viewerIsAuthor)
    XCTAssertEqual(review.headCommit, "h1")
    XCTAssertEqual(review.pendingReview, .init(id: "R1", commentCount: 2))
    XCTAssertEqual(review.threads.count, 103)
    XCTAssertEqual(review.threads[0].lines, .at(.new, 3))
    XCTAssertTrue(review.threads[0].canReply)
    XCTAssertEqual(review.threads[0].comments.map(\.isPending), [true, false])
    XCTAssertNil(review.threads[0].comments[1].author, "消えたアカウント")
    XCTAssertEqual(
      review.threads[0].comments[0].createdAt, Date(timeIntervalSince1970: 1_794_877_323))
    XCTAssertNil(review.threads[100].lines, "ファイル単位")
    XCTAssertNil(review.threads[101].lines, "古い版に付いた")
    XCTAssertNil(review.threads[102].lines, "古い版に付いたスレッドは、行の値が残っていても置かない")
  }

  func testAPushBetweenThreadPagesRereadsFromTheStart() throws {
    try serve("first.1", firstPage(head: "h1", threads([thread("old")], next: "P1")))
    try serve("threads-P1.1", nextPage(head: "h2", threads([thread("new2")], next: nil)))
    try serve("first.2", firstPage(head: "h2", threads([thread("new1")], next: "P1")))
    try serve("threads-P1.2", nextPage(head: "h2", threads([thread("new2")], next: nil)))

    let review = try XCTUnwrap(read()).get()
    XCTAssertEqual(review.threads.map(\.id), ["new1", "new2"])
    XCTAssertEqual(review.headCommit, "h2")

    try serve("threads-P1.3", nextPage(head: "h3", threads([], next: nil)))
    try serve("threads-P1.4", nextPage(head: "h4", threads([], next: nil)))
    try serve("first.3", firstPage(head: "h2", threads([], next: "P1")))
    try serve("first.4", firstPage(head: "h3", threads([], next: "P1")))
    XCTAssertEqual(read(), .failure(.reason("")))
  }

  func testAFailedThreadPageFailsTheWholeRead() throws {
    try serve("first", firstPage(threads([thread("T1")], next: "P1")))
    try serve("threads-P1.stderr", "error connecting to api.github.com\n")
    try serve("threads-P1.exit", "1")

    XCTAssertEqual(read(), .failure(.unreachable))
  }

  func write(
    _ write: GitHubReviewWrite, pendingReview: String?
  ) -> GitHubReviewWriteResult? {
    var result: GitHubReviewWriteResult?
    let done = expectation(description: "writeReview")
    GitHubCLI().writeReview(
      write, pullRequest: "PR_1", pendingReview: pendingReview, reviewedCommit: "seen"
    ) {
      result = $0
      done.fulfill()
    }
    wait(for: [done], timeout: 30)
    return result
  }

  func reply(
    _ thread: String, _ body: String, resolve: Bool = false, pendingReview: String?
  ) -> GitHubReplyResult? {
    var result: GitHubReplyResult?
    let done = expectation(description: "reply")
    GitHubCLI().reply(
      GitHubReply(thread: thread, body: body, delivery: .toPendingReview, resolve: resolve),
      pullRequest: "PR_1", pendingReview: pendingReview, reviewedCommit: "seen"
    ) {
      result = $0
      done.fulfill()
    }
    wait(for: [done], timeout: 30)
    return result
  }

  func testEveryWriteSendsItsBodyThroughStandardInput() throws {
    let bodies = [
      "1 行目\n2 行目\n\n\"引用\" と 'single'", "@path/to/file", "-F body=x", "絵文字 👍🏽🇯🇵",
      String(repeating: "長い本文 ", count: 20_000),
    ]
    var n = 0
    for body in bodies {
      let write = { (write: GitHubReviewWrite) in
        self.write(write, pendingReview: "R1")?.failure == nil
      }
      let sends: [(String, () -> Bool)] = [
        (
          "スレッドの追加",
          { write(.addThread(path: "a.swift", lines: .at(.new, 3), commit: "h1", body: body)) }
        ),
        ("返信", { self.reply("T1", body, pendingReview: "R1")?.outcome == .passed }),
        ("承認", { write(.submit(.approve, body: body)) }),
        ("コメント", { write(.submit(.comment, body: body)) }),
        ("変更の依頼", { write(.submit(.requestChanges, body: body)) }),
      ]
      for (kind, send) in sends {
        XCTAssertTrue(send(), kind)
        n += 1
        let sent = try call(n)
        XCTAssertEqual(sent.argv, ["api", "graphql", "--hostname", "github.com", "--input", "-"])
        XCTAssertEqual(sent.variables["body"] as? String, body, "\(kind) の本文")
      }
    }
    XCTAssertEqual(try call(3).variables["event"] as? String, "APPROVE")
    XCTAssertEqual(try call(4).variables["event"] as? String, "COMMENT")
    XCTAssertEqual(try call(5).variables["event"] as? String, "REQUEST_CHANGES")
  }

  func testResolvingNamesTheThreadAndAnEmptySubmissionSendsNoBody() throws {
    XCTAssertEqual(
      write(.setResolved(thread: "T1", true), pendingReview: "R1"),
      GitHubReviewWriteResult(pendingReview: "R1", failure: nil))
    XCTAssertEqual(
      write(.setResolved(thread: "T1", false), pendingReview: nil),
      GitHubReviewWriteResult(pendingReview: nil, failure: nil))
    XCTAssertEqual(
      write(.submit(.approve, body: ""), pendingReview: "R1"),
      GitHubReviewWriteResult(pendingReview: nil, failure: nil), "送信が通れば未送信は無くなる")

    XCTAssertEqual(calls(), ["resolve", "unresolve", "submit"])
    XCTAssertEqual(try call(1).variables["thread"] as? String, "T1")
    XCTAssertNil(try call(3).variables["body"])
    XCTAssertFalse(
      try String(contentsOf: dir.appendingPathComponent("in.3"), encoding: .utf8).contains("$body"),
      "本文の変数を宣言もしない")
  }

  func testAMissingPendingReviewIsCreatedInTheFewestCalls() throws {
    XCTAssertEqual(
      write(
        .addThread(path: "a.swift", lines: .at(.old, 9), commit: "h1", body: "b"),
        pendingReview: nil),
      GitHubReviewWriteResult(pendingReview: "create-id", failure: nil))
    XCTAssertEqual(calls(), ["create"])
    let created = try call(1).variables
    XCTAssertEqual(created["pr"] as? String, "PR_1")
    XCTAssertEqual(created["side"] as? String, "LEFT")
    XCTAssertEqual(created["line"] as? Int, 9)
    XCTAssertEqual(created["commit"] as? String, "h1", "行を数えた先頭のコミットにレビューを結ぶ")
    XCTAssertFalse(
      try String(contentsOf: dir.appendingPathComponent("in.1"), encoding: .utf8)
        .contains("event"), "作るときは送信の種類を渡さない")

    XCTAssertEqual(
      reply("T1", "b", pendingReview: nil),
      GitHubReplyResult(pendingReview: "create-id", outcome: .passed))
    XCTAssertEqual(calls(), ["create", "create", "reply"])
    XCTAssertEqual(try call(3).variables["review"] as? String, "create-id")
    XCTAssertEqual(
      try call(2).variables["commit"] as? String, "seen", "行を持たない返信でも、見ていた先頭に結ぶ")

    _ = reply("T1", "b", pendingReview: "R1")
    _ = write(
      .addThread(path: "a.swift", lines: .at(.new, 1), commit: "h1", body: "b"), pendingReview: "R1"
    )
    XCTAssertEqual(calls().suffix(2), ["reply", "thread"], "在れば作らない")
    XCTAssertEqual(try call(5).variables["review"] as? String, "R1")

    _ = write(.submit(.comment, body: "b"), pendingReview: nil)
    XCTAssertEqual(calls().last, "create")
    XCTAssertEqual(try call(6).variables["event"] as? String, "COMMENT")
    XCTAssertEqual(try call(6).variables["commit"] as? String, "seen", "見ていた先頭に結ぶ")

    _ = write(.submit(.comment, body: "b"), pendingReview: "R1")
    XCTAssertEqual(calls().last, "submit")
    XCTAssertNil(try call(7).variables["commit"])
  }

  func testReplyThenResolveStopsAtAFailedReply() throws {
    XCTAssertEqual(reply("T1", "b", resolve: true, pendingReview: "R1")?.outcome, .passed)
    XCTAssertEqual(calls(), ["reply", "resolve"])

    try serve("resolve.exit", "1")
    guard case .repliedOnly = reply("T1", "b", resolve: true, pendingReview: "R1")?.outcome else {
      return XCTFail("解決だけが通らず、返信が通ったことは分かる")
    }
    try serve("resolve.exit", "0")

    try serve("reply", #"{"data":{"m":null},"errors":[{"type":"NOT_FOUND"}]}"#)
    try serve("reply.stderr", "gh: Could not resolve to a node\n")
    try serve("reply.exit", "1")
    XCTAssertEqual(
      reply("T1", "b", resolve: true, pendingReview: nil),
      GitHubReplyResult(
        pendingReview: nil, outcome: .failed(.reason("gh: Could not resolve to a node"))))
    XCTAssertEqual(calls().suffix(3), ["create", "reply", "deleteReview"], "解決は送らない")
  }

  func testAWriteGitHubRejectsFailsWithItsReason() throws {
    try serve("thread", #"{"data":{"m":null},"errors":[{"message":"Line could not be resolved"}]}"#)
    try serve("thread.stderr", "gh: Line could not be resolved\n")
    try serve("thread.exit", "1")
    XCTAssertEqual(
      write(
        .addThread(path: "a.swift", lines: .at(.new, 99), commit: "h1", body: "b"),
        pendingReview: "R1"),
      GitHubReviewWriteResult(
        pendingReview: "R1", failure: .reason("gh: Line could not be resolved")))

    try serve("resolve", #"{"data":{"m":null}}"#)
    XCTAssertEqual(
      write(.setResolved(thread: "T1", true), pendingReview: "R1")?.failure, .reason(""))
  }
}
