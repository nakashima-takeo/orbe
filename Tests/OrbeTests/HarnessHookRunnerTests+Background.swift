import XCTest

@testable import Orbe

@MainActor
extension HarnessHookRunnerTests {
  private func afterExit(_ body: String) -> String {
    "(until ps -o stat= -p $$ | grep -q Z; do sleep 0.02; done; sleep 0.3; \(body)) & "
  }

  func testADecisionStandsWhateverABackgroundChildWritesLater() throws {
    var limits = HarnessHookRunner.Limits.standard
    limits.maxStdoutBytes = 64
    let runner = HarnessHookRunner(limits: limits, pathProvider: { "/usr/bin:/bin" })
    let decisions: [(String, HarnessHookPermissionEvaluation)] = [
      ("deny", .decided(.deny)), ("allow", .decided(.allow)),
    ]
    for (decision, expected) in decisions {
      for later in ["echo done", "printf '%200s' ''"] {
        let handler = try hook("\(decision)", afterExit(later) + decide(decision))
        XCTAssertEqual(try evaluate([handler], runner: runner), expected, "\(decision): \(later)")
      }
    }
  }

  func testADecisionWrittenByAnotherProcessAfterTheHandlerExitsIsRead() throws {
    XCTAssertEqual(
      try evaluate([hook("late", afterExit(decide("deny")) + "exit 0")]), .decided(.deny))
  }
}
