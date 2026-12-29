import OrbeTestSupport
import XCTest

@testable import Orbe

final class GitHubCLIBranchFetchTests: OrbeTestCase {
  private var dir: URL!
  private var log: String!
  private var gate: URL { dir.appendingPathComponent("gate") }

  override func setUpWithError() throws {
    dir = TestScratch.caseDir
      .appendingPathComponent("orbe-gh-branch-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    log = dir.appendingPathComponent("lanes.log").path
    try FileManager.default.createDirectory(at: gate, withIntermediateDirectories: true)
    let script = """
      #!/bin/sh
      [ "$1 $2 $3 $4 $5 $6" = "api --hostname github.com -X GET repos/o/r/pulls" ] || exit 1
      shift 6
      head=""; state=""
      while [ $# -gt 0 ]; do
        [ "$1" = "-f" ] || exit 1
        case "$2" in
          head=o:*) head="${2#head=o:}" ;;
          state=*) state="${2#state=}" ;;
        esac
        shift 2
      done
      if [ -f all.json ]; then
        echo "$head $state" >> requests.log
        if [ -f "$state.stderr" ]; then
          /bin/cat "$state.stderr" >&2
          exit 1
        fi
        exec /bin/cat "$state.json"
      fi
      [ -n "$head" ] && [ "$state" = "all" ] || exit 1
      printf 'S\\n' >> "\(log!)"
      end=$(( $(date +%s) + 60 ))
      while [ -d "\(gate.path)" ]; do
        [ "$(date +%s)" -lt "$end" ] || exit 1
        sleep 0.05
      done
      printf 'E\\n' >> "\(log!)"
      case "$head" in
        bad/*) exit 1 ;;
      esac
      printf '[{"number":1,"state":"open","base":{"ref":"main"},'
      printf '"head":{"ref":"%s","repo":{"owner":{"login":"o"},"name":"r"}}}]' "$head"
      """
    let gh = dir.appendingPathComponent("gh").path
    try script.write(toFile: gh, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gh)
    let path = dir.path
    ShellPATH.shared = ShellPATH(probe: { path })
  }

  private func pr(
    _ number: Int, state: String = "open", repo: String = "r", head: String = "feat",
    created: Int? = nil, merged: Bool = false
  ) -> String {
    let seconds = created ?? number
    let time = String(format: "2026-01-01T00:%02d:%02dZ", seconds / 60, seconds % 60)
    let mergedAt = merged ? #""2026-01-02T00:00:00Z""# : "null"
    return """
      {"number":\(number),"state":"\(state)","created_at":"\(time)","merged_at":\(mergedAt),
       "base":{"ref":"main"},
       "head":{"ref":"\(head)","repo":{"owner":{"login":"o"},"name":"\(repo)"}}}
      """
  }

  private func fetch(
    all: [String], open: [String]? = nil, file: StaticString = #filePath, line: UInt = #line
  ) throws -> GitHubBranchPRFetch {
    let log = dir.appendingPathComponent("requests.log")
    try "".write(to: log, atomically: true, encoding: .utf8)
    func write(_ page: [String], to name: String) throws {
      try "[\(page.joined(separator: ","))]".write(
        to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }
    try write(all, to: "all.json")
    if let open { try write(open, to: "open.json") }

    let head = GitHubBranchRef(repo: GitHubRepoName(nameWithOwner: "o/r"), branch: "feat")
    var result: GitHubBranchPRFetch?
    let done = expectation(description: "branchPullRequests")
    let query = GitHubBranchPRQuery(head: head, repository: head.repo, mode: .allWithOpenFallback)
    GitHubCLI().branchPullRequests(cwd: dir.path, queries: [query]) { _, fetched in
      result = fetched
      done.fulfill()
    }
    wait(for: [done], timeout: 30)
    let requests = try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
    XCTAssertEqual(
      requests, open == nil ? ["feat all"] : ["feat all", "feat open"], file: file, line: line)
    return try XCTUnwrap(result, file: file, line: line)
  }

  func testBothQueryLimitsUseTheCountBeforeHeadFiltering() throws {
    let numbers = Array((1...99).reversed())
    let open = numbers.map { pr($0) }
    let full = [pr(100, repo: "other")] + open

    for result in [try fetch(all: open), try fetch(all: full, open: open)] {
      guard case .loaded(let prs) = result else { return XCTFail("\(result)") }
      XCTAssertEqual(prs.map(\.number), numbers)
    }
    XCTAssertEqual(try fetch(all: full, open: full), .truncated)
  }

  func testOpenQueryReplacesOpenPRsAndMergesHistoryByCreationDate() throws {
    let history = Array((6...100).reversed())
    let all =
      [
        pr(104, state: "closed", created: 106, merged: true), pr(105, state: "closed"),
        pr(103), pr(102), pr(101, state: "closed", repo: "other"),
      ] + history.map { pr($0, state: "closed") }
    let open = [pr(105), pr(102), pr(5, repo: "other"), pr(1)]

    let result = try fetch(all: all, open: open)

    guard case .loaded(let prs) = result else { return XCTFail("\(result)") }
    XCTAssertEqual(prs.map(\.number), [104, 105, 102] + history + [1])
    XCTAssertEqual(prs.first?.state, "MERGED")
    XCTAssertEqual(prs.filter { $0.state == "OPEN" }.map(\.number), [105, 102, 1])
  }

  func testOpenQueryFailureDiscardsTheIncompleteHistory() throws {
    let history = (1...100).reversed().map { pr($0, state: "closed") }
    XCTAssertEqual(try fetch(all: history, open: [pr(1, state: "unknown")]), .failed(.reason("")))

    try "error connecting to api.github.com".write(
      to: dir.appendingPathComponent("open.stderr"), atomically: true, encoding: .utf8)
    XCTAssertEqual(try fetch(all: history, open: []), .failed(.unreachable))
  }

  func testOpenQueryFailureReportsOnlyOpenPRsWithTheRequestedHead() throws {
    let history = (1...98).reversed().map { pr($0, state: "closed") }
    let otherRepo = pr(100, repo: "other")
    let invalid = [pr(1, state: "unknown")]

    XCTAssertEqual(
      try fetch(all: [otherRepo, pr(99)] + history, open: invalid),
      .failed(.reason(""), confirmedOpenPR: true))
    XCTAssertEqual(
      try fetch(all: [otherRepo, pr(99, head: "other")] + history, open: invalid),
      .failed(.reason(""), confirmedOpenPR: false))
  }

  func testEachHeadLandsSeparatelyAndFailuresStayLocal() throws {
    let repo = GitHubRepoName(nameWithOwner: "o/r")
    let heads = (0..<9).map {
      GitHubBranchRef(repo: repo, branch: $0 == 3 ? "bad/x" : "feat/\($0)")
    }
    var landed: [GitHubBranchRef: GitHubBranchPRFetch] = [:]
    let done = expectation(description: "branchPullRequests")
    done.expectedFulfillmentCount = heads.count
    let queries = heads.map {
      GitHubBranchPRQuery(head: $0, repository: repo, mode: .allWithOpenFallback)
    }
    GitHubCLI().branchPullRequests(cwd: dir.path, queries: queries) { query, prs in
      landed[query.head] = prs
      done.fulfill()
    }
    pumpMain(until: { started() == 4 }, "上限の 4 本が同時に走る")
    XCTAssertTrue(holds(for: 0.2) { started() == 4 }, "4 本が走っているあいだ、5 本めは始まらない")
    try FileManager.default.removeItem(at: gate)
    wait(for: [done], timeout: 30)

    XCTAssertEqual(Set(landed.keys), Set(heads))
    for head in heads {
      if head.branch == "bad/x" {
        XCTAssertEqual(landed[head], .failed(.reason("")))
      } else {
        guard case .loaded(let prs) = landed[head] else { return XCTFail(head.branch) }
        XCTAssertEqual(prs.map(\.head), [head])
      }
    }
    XCTAssertLessThanOrEqual(maxOverlap(), 4, "同時実行は上限（4）を超えない")
    XCTAssertGreaterThan(maxOverlap(), 1, "直列に積み上がっていない")
  }

  private func started() -> Int {
    let marks = (try? String(contentsOfFile: log, encoding: .utf8))?.split(separator: "\n") ?? []
    return marks.filter { $0 == "S" }.count
  }

  private func maxOverlap() -> Int {
    let marks = (try? String(contentsOfFile: log, encoding: .utf8))?.split(separator: "\n") ?? []
    var running = 0
    var peak = 0
    for mark in marks {
      running += mark == "S" ? 1 : -1
      peak = max(peak, running)
    }
    return peak
  }
}
