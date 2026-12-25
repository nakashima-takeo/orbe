import Foundation
import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

extension JobRunnerTests {
  func testPlannedRunsCanBeOperated() throws {
    openRunner { JobStoreTests.base }
    serveControl()
    let rule: JobFields = ["kind": "interval", "minutes": 60, "from": "2027-01-15T00:00:00Z"]
    try register(
      "job", ["triggers": [["id": "hourly", "kind": "schedule", "rule": rule]]],
      steps: [Self.shell("a", "true")])
    func plans() -> [String: [String]] {
      let plans = rows(orb(["plans", "job", "--days", "1"]).stdout)
      return Dictionary(uniqueKeysWithValues: plans.map { ($0[3], Array($0[4...5])) })
    }
    let times = plans().keys.sorted()
    func operate(_ action: String, _ time: Int, _ more: [String] = []) -> String {
      orb([action, "job", "--trigger", "hourly", "--at", times[time]] + more).stdout
    }

    for time in [0, 1] { _ = operate("hold", time) }
    _ = operate("release", 1)
    _ = operate("skip", 2)
    _ = operate("reschedule", 3, ["--to", times[4]])
    let run = operate("run-now", 5).trimmingCharacters(in: .newlines)

    let changed = plans()
    XCTAssertEqual(
      (0...5).map { changed[times[$0]] },
      [
        [times[0], "held"], [times[1], "planned"], [times[2], "skipped"], [times[4], "planned"],
        [times[4], "planned"], [times[5], "started"],
      ])
    orb(["wait", run])
  }

  func testStepsAndRunsCanBeOperated() throws {
    openRunner()
    serveControl()
    let gate = try CommandGate()
    try register(
      "job", ["concurrency": ["kind": "queue"]],
      steps: [
        Self.shell("a", gate.wait), Self.shell("b", "true", ["dependsOn": ["a"]]),
        Self.shell("c", "true", ["dependsOn": ["b"]]),
        Self.shell("d", "true", ["dependsOn": ["c"]]),
      ])
    let (started, waiting) = (try start("job"), try start("job"))
    let run = started.uuidString

    for (action, step) in [("hold", "b"), ("hold", "c"), ("release", "c"), ("skip", "d")] {
      orb([action, run, "--step", step])
    }
    let steps = try stored(started).steps
    XCTAssertEqual(["b", "c", "d"].map { steps[$0]?.mark }, [.hold, nil, .skip])

    XCTAssertEqual(orb(["open-conversation", run, "--step", "b"]).stdout, "7\n")
    orb(["open-conversation", run, "--step", "none"], status: 1)

    XCTAssertEqual(orb(["cancel-waiting", "job"]).stdout, "ok: cancel-waiting job (runs: 1)\n")
    XCTAssertEqual(try stored(waiting).status, .cancelled)

    orb(["cancel", run])
    XCTAssertTrue(orb(["wait", run], status: 4).stdout.hasPrefix("cancelled\t"))
  }
}
