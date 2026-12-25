import Foundation
import XCTest

@testable import Orbe

extension OrbeCliProcessTests {
  func testHelpDefaultTimeoutsMatchControl() {
    let agent = ControlProcess.orbWithoutServer(["agent", "--help"])
    XCTAssertEqual(agent.status, 0, "agent --help は socket 不達でも exit 0: \(agent.stderr)")
    XCTAssertTrue(
      agent.stdout.contains("--timeout-ms defaults to \(WaitTimeout.launchDefaultMs)"),
      "agent --help の spawn / resume の既定が WaitTimeout.launchDefaultMs と食い違っている: \(agent.stdout)")
    XCTAssertTrue(
      agent.stdout.contains("(default \(WaitTimeout.promptDefaultMs) ms)"),
      "agent --help の prompt の既定が WaitTimeout.promptDefaultMs と食い違っている: \(agent.stdout)")

    let wait = ControlProcess.orbWithoutServer(["wait", "--help"])
    XCTAssertEqual(wait.status, 0, "wait --help は socket 不達でも exit 0: \(wait.stderr)")
    XCTAssertTrue(
      wait.stdout.contains("--timeout-ms defaults to \(WaitTimeout.eventDefaultMs)"),
      "wait --help の既定が WaitTimeout.eventDefaultMs と食い違っている: \(wait.stdout)")

    let job = ControlProcess.orbWithoutServer(["job", "--help"])
    XCTAssertEqual(job.status, 0, "job --help は socket 不達でも exit 0: \(job.stderr)")
    XCTAssertTrue(
      job.stdout.contains("(default \(WaitTimeout.promptDefaultMs) ms)"),
      "job --help の wait の既定が WaitTimeout.promptDefaultMs と食い違っている: \(job.stdout)")
  }

  func testJobHelpLimitsMatchControl() {
    let job = ControlProcess.orbWithoutServer(["job", "--help"])
    XCTAssertEqual(job.status, 0, job.stderr)
    let help = job.stdout.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    let dryRun = JobLimits.dryRunDays
    func span(_ limit: IntLimit) -> String {
      "(default \(limit.defaultValue), max \(limit.range.upperBound))"
    }

    for text in [
      "next --days days (\(dryRun.range.lowerBound) to \(dryRun.range.upperBound), "
        + "default \(dryRun.defaultValue))",
      "next --days days \(span(JobLimits.planDays))",
      "--limit runs \(span(JobLimits.runsPerPage))",
      "--tail-bytes is per output \(span(JobLimits.logTailBytes))",
      "any JSON up to \(JobLimits.emittedPayloadBytes) bytes",
      "when they are \(JobLimits.shownValueBytes) bytes or smaller",
    ] {
      XCTAssertTrue(help.contains(text), "job --help に「\(text)」が無い: \(job.stdout)")
    }
  }

  func testTabHelpListsEveryKeyName() throws {
    let outcome = ControlProcess.orbWithoutServer(["tab", "--help"])
    XCTAssertEqual(outcome.status, 0, "tab --help は socket 不達でも exit 0: \(outcome.stderr)")
    let line = try XCTUnwrap(
      outcome.stdout.split(separator: "\n").first { $0.hasPrefix("KEYS: ") },
      "tab --help に KEYS: 行が無い: \(outcome.stdout)")
    let listed = line.dropFirst("KEYS: ".count).split(separator: ",").map {
      $0.trimmingCharacters(in: .whitespaces)
    }
    XCTAssertEqual(
      Set(listed), Set(ControlKey.namedKeys.keys),
      "tab --help の KEYS が ControlKey と食い違っている")
  }

  func testConfigHelpListsEveryRegistryKey() throws {
    let outcome = ControlProcess.orbWithoutServer(["config", "--help"])
    XCTAssertEqual(outcome.status, 0, "config --help は socket 不達でも exit 0: \(outcome.stderr)")
    let line = try XCTUnwrap(
      outcome.stdout.split(separator: "\n").first { $0.hasPrefix("KEYS: ") },
      "config --help に KEYS: 行が無い: \(outcome.stdout)")
    let listed = line.dropFirst("KEYS: ".count).split(separator: ",").map {
      $0.trimmingCharacters(in: .whitespaces)
    }
    XCTAssertEqual(
      Set(listed), Set(SettingsRegistry.all.map(\.key)),
      "config --help の KEYS が SettingsRegistry と食い違っている")
  }

  func testConfigSetHelpAssignsATypeToEveryRegistryKey() throws {
    let outcome = ControlProcess.orbWithoutServer(["config", "set", "--help"])
    XCTAssertEqual(
      outcome.status, 0, "config set --help は socket 不達でも exit 0: \(outcome.stderr)")
    let lines = outcome.stdout.split(separator: "\n", omittingEmptySubsequences: false)
    let breakdown = lines.drop { !$0.hasPrefix("KEYS: ") }.dropFirst()
      .prefix { !$0.hasPrefix("--workspace") }
    XCTAssertFalse(breakdown.isEmpty, "config set --help に型内訳が無い: \(outcome.stdout)")
    let listed = Set(
      breakdown.joined(separator: " ").split(whereSeparator: { $0 == "," || $0.isWhitespace })
        .map(String.init))
    for key in SettingsRegistry.all.map(\.key) {
      XCTAssertTrue(listed.contains(key), "config set --help の型内訳に \(key) が無い")
    }
  }

  func testUsageShowsCurrentWhereTheWorkspaceFlagRequiresAValue() throws {
    let help = ControlProcess.orbWithoutServer(["--help"])
    XCTAssertEqual(help.status, 0, "orb --help は socket 不達でも exit 0: \(help.stderr)")
    let usageLines = help.stdout.split(separator: "\n", omittingEmptySubsequences: false)
      .drop { $0 != "USAGE:" }.dropFirst()
      .prefix { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { $0.contains("--workspace") }
    XCTAssertFalse(usageLines.isEmpty, "USAGE に --workspace を持つ行が無い: \(help.stdout)")

    var measured: [String] = []
    for line in usageLines {
      let command = line.split(separator: " ").dropFirst()
        .prefix { !"[<(".contains($0.first ?? " ") }.map(String.init)
      let bare = ControlProcess.orbWithoutServer(command + ["--workspace"])
      guard bare.stderr.contains("--workspace requires an <id>") else { continue }
      measured.append(line)
      let current = ControlProcess.orbWithoutServer(command + ["--workspace", "current"])
      let value = current.stderr.contains("not current") ? "<id>" : "<id|current>"
      XCTAssertTrue(
        line.contains("--workspace \(value)"),
        "値必須の --workspace が current を取るかどうかを、usage が正しく示していない: \(line)")
    }
    XCTAssertFalse(
      measured.isEmpty, "値必須の --workspace を持つコマンドが 1 つも見つからない（判定の空振り）")
  }
}
