import XCTest

@testable import Orbe

final class GitHangFixtureTests: OrbeTestCase {
  func testInstalledExecutableCostsNoFirstExecEvaluation() throws {
    let fixture = try GitHangFixture()

    let marker = fixture.dir.appendingPathComponent("hook-ran").path
    var firsts: [TimeInterval] = []
    var seconds: [TimeInterval] = []
    for round in 0..<3 {
      try fixture.installHook("pre-commit", body: "echo \(round) >> \"\(marker)\"\nexit 0")
      firsts.append(try commitDuration(fixture, message: "first-\(round)"))
      seconds.append(try commitDuration(fixture, message: "second-\(round)"))
      XCTAssertEqual(
        try hookRunCount(marker), 2 * (round + 1),
        "前提: このラウンドの 2 回の commit で hook が走っている（偽ならこのテストは何も測らない）")
    }

    let fastestFirst = try XCTUnwrap(firsts.min())
    let fastestSecond = try XCTUnwrap(seconds.min())
    let gap = fastestFirst - fastestSecond
    XCTAssertLessThan(
      gap, 0.05,
      "fixture が置いた hook の初回 exec に評価コストが乗っている（差 \(gap)s）"
        + "。priming が効いていれば差は ±10ms、外すと 3 組すべての 1 回目に 150〜450ms が乗る")
  }

  private func hookRunCount(_ marker: String) throws -> Int {
    try String(contentsOfFile: marker, encoding: .utf8).split(separator: "\n").count
  }

  private func commitDuration(_ fixture: GitHangFixture, message: String) throws -> TimeInterval {
    try message.appending("\n").write(
      toFile: (fixture.root as NSString).appendingPathComponent("a.txt"), atomically: true,
      encoding: .utf8)
    XCTAssertTrue(fixture.git(["add", "-A"]).isSuccess)

    let start = Date()
    XCTAssertTrue(fixture.git(["commit", "-qm", message]).isSuccess)
    return Date().timeIntervalSince(start)
  }
}
