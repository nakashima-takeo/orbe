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
      [ "$1 $2 $3 $4" = "api -X GET repos/{owner}/{repo}/pulls" ] || exit 1
      shift 4
      head=""; state=""
      while [ $# -gt 0 ]; do
        [ "$1" = "-f" ] || exit 1
        case "$2" in
          head=o:*) head="${2#head=o:}" ;;
          state=*) state="${2#state=}" ;;
        esac
        shift 2
      done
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

  func testEachHeadLandsSeparatelyAndFailuresStayLocal() throws {
    let repo = GitHubRepoName(nameWithOwner: "o/r")
    let heads = (0..<9).map {
      GitHubBranchRef(repo: repo, branch: $0 == 3 ? "bad/x" : "feat/\($0)")
    }
    var landed: [GitHubBranchRef: GitHubBranchPRFetch] = [:]
    let done = expectation(description: "branchPullRequests")
    done.expectedFulfillmentCount = heads.count
    GitHubCLI().branchPullRequests(cwd: dir.path, heads: heads) { head, prs in
      landed[head] = prs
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
