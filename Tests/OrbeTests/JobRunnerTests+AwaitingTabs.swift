import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

extension JobRunnerTests {
  func testNothingStartsUntilTheTabsAreKnown() throws {
    var now = Self.at("08:00")
    openRunner { now }
    try register("planned", ["triggers": [Self.hourly()]], steps: [Self.shell("a", "true")])
    try register("requested", steps: [Self.shell("a", "true")])
    runner.isAwaitingTabs = true

    now = Self.at("09:00")
    runner.tick()
    XCTAssertEqual(try history("planned"), [])
    let requested = try start("requested")
    XCTAssertEqual(try attempts(requested), [])
    XCTAssertEqual(try history("planned"), [], "手動の起動が、予定の時刻を過ぎた実行も始めている")

    runner.isAwaitingTabs = false

    XCTAssertEqual(try ended(requested).status, .succeeded)
    XCTAssertEqual(try settledHistory("planned"), ["hourly 09:00Z succeeded"])
  }

  func testAWorktreeStaysUntilTheTabsAreKnown() throws {
    let repo = try openRepository()
    let gate = try CommandGate()
    try register("job", Self.location(), steps: [Self.shell("a", gate.wait)])
    let id = try start("job")
    pumpMain(until: { (try? attempts(id).isEmpty) == false }, timeout: 20, "ステップが始まらない")

    runner.isAwaitingTabs = true
    try gate.open()
    XCTAssertEqual(try ended(id).status, .succeeded)
    XCTAssertEqual(runner.reclaimingRepositories, [], "作業場を片付け始めている")
    XCTAssertEqual(try worktree(of: id).state, .ready)

    runner.isAwaitingTabs = false

    assertRemoved(try settledWorktree(of: id), from: repo)
  }
}
