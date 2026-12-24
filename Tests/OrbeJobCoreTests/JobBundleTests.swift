import OrbeJobCore
import XCTest

/// 書き出しの JSON の検証。
///
/// 壊れると何が起きるか。何十件ものジョブを入れた JSON の、どこを直せばよいかが分からない。同じ ID が 2 つある JSON を読み込むと、
/// アプリが異常終了する。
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
