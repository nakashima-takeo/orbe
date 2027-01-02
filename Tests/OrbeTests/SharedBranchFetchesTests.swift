import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class SharedBranchFetchesTests: OrbeTestCase {
  func testStoppingOneOfTheWaitersLeavesTheSharedFetchRunning() throws {
    let fixture = try GitHangFixture()
    let bare = fixture.dir.appendingPathComponent("origin.git").path
    let count = fixture.dir.appendingPathComponent("count").path
    let server = try fixture.installScript(
      "upload-pack.sh",
      body: "echo x >> '\(count)'\n\(fixture.waitingBody)\nexec git upload-pack \"$@\"")
    for args in [
      ["clone", "-q", "--bare", fixture.root, bare], ["remote", "add", "origin", bare],
      ["config", "remote.origin.uploadpack", server],
    ] { XCTAssertTrue(fixture.git(args).isSuccess, "\(args)") }
    let repo = try XCTUnwrap(try gitResult { GitRepo.open(cwd: fixture.root, completion: $0) }.repo)
    let fetches = SharedBranchFetches()
    let handles = [GitRunner.Handle(), GitRunner.Handle()]
    var results: [Int: GitRemoteBranchFetch?] = [:]
    for (index, handle) in handles.enumerated() {
      Task {
        results.updateValue(
          await fetches.fetch(remote: "origin", branch: "main", in: repo, handle: handle),
          forKey: index)
      }
    }
    XCTAssertTrue(fixture.pumpUntilHung())

    handles[0].cancel()
    pumpMain(until: { results[0] != nil })
    XCTAssertEqual(results[0], .some(nil))
    XCTAssertTrue(holds(for: 0.3) { results[1] == nil })

    fixture.release()
    pumpMain(until: { results[1] != nil }, timeout: 20)
    XCTAssertEqual(results[1], .tracked)
    XCTAssertEqual(try String(contentsOfFile: count, encoding: .utf8), "x\n")
  }
}
