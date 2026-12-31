import XCTest

extension AgentPluginInstallerTests {
  private var agyInstallCalls: [String] {
    ["plugin install \(pkg.path)/plugins/orbe-agent"]
  }

  func testAgyIsReinstalledFromThePluginDirectory() throws {
    try placeFakeCLI("agy")
    let log = try runBundledScript(commands: ["agy"])
    XCTAssertEqual(log, ["start agy", "ok agy", "complete"])
    XCTAssertEqual(calls(of: "agy"), agyInstallCalls)
  }

  func testMissingClaudeAndCodexDoNotPreventAgyInstallation() throws {
    try placeFakeCLI("agy")
    let log = try runBundledScript(commands: ["claude", "codex", "agy"])
    XCTAssertEqual(
      log,
      [
        "start claude", "skip claude", "start codex", "skip codex", "start agy", "ok agy",
        "complete",
      ])
    XCTAssertEqual(calls(of: "agy"), agyInstallCalls)
  }

  func testAgyInstallFailureIsAnError() throws {
    try placeFakeCLI("agy", install: "exit 1")
    let log = try runBundledScript(commands: ["agy"])
    XCTAssertEqual(log, ["start agy", "ng agy", "complete"])
    XCTAssertEqual(calls(of: "agy"), agyInstallCalls)
  }

  func testAgyInstallTimeoutIsAnErrorEvenWhenTheCLIExitsZeroOnSIGTERM() throws {
    let run = try runWithUnresponsiveCLI("agy", at: .install)
    XCTAssertEqual(run.log, ["start agy", "ng agy", "complete"])
    XCTAssertEqual(run.calls, agyInstallCalls)
  }

  func testInstallerWaitsForForcedTerminationWhenAgyIgnoresSIGTERM() throws {
    let run = try runWithUnresponsiveCLI("agy", at: .install, ignoringTerm: true)
    XCTAssertEqual(run.log, ["start agy", "ng agy", "complete"])
    XCTAssertEqual(run.calls, agyInstallCalls)
  }
}
