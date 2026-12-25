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
      head=""
      while [ $# -gt 0 ]; do
        if [ "$1" = "--head" ]; then head="$2"; fi
        shift
      done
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
      printf '[{"number":1,"headRefName":"%s","state":"OPEN","baseRefName":"main",' "$head"
      printf '"headRepositoryOwner":{"login":"o"},"headRepository":{"name":"r"}}]'
      """
    let gh = dir.appendingPathComponent("gh").path
    try script.write(toFile: gh, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gh)
    let path = dir.path
    ShellPATH.shared = ShellPATH(probe: { path })
  }

  func testEachHeadLandsSeparatelyAndFailuresStayLocal() throws {
    let heads = (0..<9).map { $0 == 3 ? "bad/x" : "feat/\($0)" }
    var landed: [String: Result<[GitHubBranchPR], GitHubFailure>] = [:]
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

    XCTAssertEqual(Set(landed.keys), Set(heads), "head ごとに 1 回ずつ返る")
    XCTAssertEqual(
      try landed["feat/0"]?.get().first?.headRefName, "feat/0", "取れた head は自分の結果を受ける")
    XCTAssertEqual(landed["bad/x"], .failure(.reason("")), "落ちた head だけが失敗")
    XCTAssertEqual(
      landed.values.filter { (try? $0.get()) != nil }.count, heads.count - 1,
      "1 本の失敗が他を巻き込まない")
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
