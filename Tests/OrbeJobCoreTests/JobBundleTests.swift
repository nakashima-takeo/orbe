import OrbeJobCore
import XCTest

final class JobBundleTests: XCTestCase {
  func testEveryErrorIsReportedAtItsPlaceInTheBundle() throws {
    let bundle: Fields = [
      "version": 1,
      "calendars": [["id": "jp"], ["id": "us", "timeZone": "Mars"], ["id": "jp"]],
      "resources": [
        ["name": "db", "capacity": 0], ["name": "gpu", "capacity": 1],
        ["name": "gpu", "capacity": 1],
      ],
      "jobs": [
        ["definition": Fixture.job(["id": "a"])],
        [
          "enabled": "no",
          "definition": Fixture.job(steps: [Fixture.command("x", ["when": "1 +"])]),
        ],
        ["definition": Fixture.job(["id": "a"])],
      ],
    ]
    let json = try JSONValue(json: JSONSerialization.data(withJSONObject: bundle))

    XCTAssertThrowsError(try JobBundle(json)) { error in
      XCTAssertEqual(
        (error as? JobDefinitionError)?.issues.map(\.place).sorted(),
        [
          "calendars[1].timeZone", "calendars[2].id", "jobs[1].definition.steps[0].when",
          "jobs[1].enabled", "jobs[2].definition.id", "resources[0].capacity", "resources[2].name",
          "version",
        ])
    }
  }
}
