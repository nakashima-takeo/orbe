import XCTest

@testable import Orbe

final class WorktreeBaseChoicesTests: OrbeTestCase {

  private func roles(_ choices: [WorktreeBaseChoice]) -> [WorktreeBaseRole] { choices.map(\.role) }

  func testSameNameMergesIntoTheEarlierRole() {
    let choices = WorktreeBaseChoices.build(
      facts: WorktreeBaseFacts(
        previous: "origin/main", defaultBranch: "origin/main", current: "origin/main"),
      picked: "origin/main")
    XCTAssertEqual(roles(choices), [.previous, .other])
  }

  func testPreviousMatchingOriginHEADKeepsTheDefaultBase() {
    let name = "origin/team/main"
    let choices = WorktreeBaseChoices.build(
      facts: WorktreeBaseFacts(previous: name, defaultBranch: name, current: nil), picked: nil)

    XCTAssertEqual(choices.first?.role, .previous)
    XCTAssertEqual(choices.first?.base, .defaultBranch)
  }

  func testPreviousMatchingFallbackMainKeepsTheNamedBase() {
    let choices = WorktreeBaseChoices.build(
      facts: WorktreeBaseFacts(previous: "main", defaultBranch: "main", current: nil), picked: nil)

    XCTAssertEqual(choices.first?.role, .previous)
    XCTAssertEqual(choices.first?.base, .ref("main"))
  }

  func testMissingFactsAreLeftOut() {
    let choices = WorktreeBaseChoices.build(
      facts: WorktreeBaseFacts(previous: nil, defaultBranch: "main", current: nil), picked: nil)
    XCTAssertEqual(roles(choices), [.defaultBranch, .other])
    XCTAssertEqual(roles(WorktreeBaseChoices.build(facts: nil, picked: nil)), [.other])
  }
}
