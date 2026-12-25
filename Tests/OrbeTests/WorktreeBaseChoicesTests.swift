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

  func testMissingFactsAreLeftOut() {
    let choices = WorktreeBaseChoices.build(
      facts: WorktreeBaseFacts(previous: nil, defaultBranch: "main", current: nil), picked: nil)
    XCTAssertEqual(roles(choices), [.defaultBranch, .other])
    XCTAssertEqual(roles(WorktreeBaseChoices.build(facts: nil, picked: nil)), [.other])
  }
}
