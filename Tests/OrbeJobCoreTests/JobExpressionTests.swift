import OrbeJobCore
import XCTest

final class JobExpressionTests: XCTestCase {
  private static let values = JobValues(
    params: [
      "count": .number(3),
      "config": .object([
        "labels": .array([.string("bug"), .string("ui")]), "max size": .number(10),
      ]),
    ],
    steps: [
      "a": .init(
        status: .failed, exitCode: 2, output: "2 failures\r\ndone",
        json: .object(["ok": .bool(false), "items": .array([.object(["id": .number(7)])])]))
    ],
    triggerID: "night", triggerKind: .schedule,
    payload: .object([
      "branch": .string("main"), "none": .null, "labels": .array([.string("bug")]),
      "file": .string("ガイド".decomposedStringWithCanonicalMapping),
    ]), artifacts: "/runs/1")

  private func evaluate(_ condition: String) throws -> Bool {
    let job = try Fixture.define(
      Fixture.job(
        [
          "params": [
            "count": ["type": "number", "default": 0],
            "config": ["type": "object", "default": Fields()],
          ],
          "triggers": [Fixture.trigger("night", "customEvent", ["event": "e"])],
        ],
        steps: [
          Fixture.command("a"),
          Fixture.command("b", ["dependsOn": ["a"], "on": "any", "when": condition]),
        ]))
    return try XCTUnwrap(job.steps[1].when).evaluate(Self.values)
  }

  func testConditionsCompareTheReferencedValues() throws {
    let conditions: [(String, Bool)] = [
      ("steps.a.status == 'failed'", true), ("steps.a.status != \"failed\"", false),
      ("steps.a.exitCode < 2", false), ("steps.a.exitCode <= 2", true),
      ("steps.a.exitCode > 2", false), ("steps.a.exitCode >= 2", true), ("'a' < 'b'", true),
      ("steps.a.output contains 'fail'", true), ("'pass' in steps.a.output", false),
      ("steps.a.output contains '\\n'", true), ("'' in steps.a.output", true),
      ("trigger.payload.file contains 'ガ'", true), ("trigger.payload.file contains 'カ'", false),
      ("params.config.labels contains 'ui'", true), ("params.count in [1, 2]", false),
      ("params.config.labels[0] == 'bug'", true), ("params.config['max size'] == 10", true),
      ("steps.a.json.items[0].id == 7", true), ("steps.a.json.ok", false),
      ("trigger.id == 'night'", true), ("trigger.kind == 'schedule'", true),
      ("trigger.payload.branch == 'main'", true), ("run.artifacts == '/runs/1'", true),
    ]
    for (condition, expected) in conditions {
      XCTAssertEqual(try evaluate(condition), expected, condition)
    }
  }

  func testOperatorsBindFromOrToFallback() throws {
    let conditions: [(String, Bool)] = [
      ("true || false && false", true), ("(true || false) && params.count == 0", false),
      ("(!true && false) == false", true), ("!params.count == 0", true),
      ("params.count == trigger.payload.none ?? 3", true),
    ]
    for (condition, expected) in conditions {
      XCTAssertEqual(try evaluate(condition), expected, condition)
    }
  }

  func testAMissingValueIsAnErrorUnlessComparedWithNullOrGivenAFallback() throws {
    for condition in [
      "trigger.payload.tag == 'v1'", "trigger.payload.tag != 'v1'", "trigger.payload.tag",
      "trigger.payload.tag contains 'v'", "trigger.payload.tag in ['v1']",
      "trigger.payload.tag == trigger.payload.tag",
      "steps.a.exitCode == 2 && trigger.payload.tag > 1",
    ] {
      XCTAssertThrowsError(try evaluate(condition), condition) {
        let reason = ($0 as? ExpressionValueError)?.reason ?? ""
        XCTAssertTrue(reason.contains("trigger.payload.tag"), "\(condition): \($0)")
      }
    }
    XCTAssertThrowsError(try evaluate("trigger.payload.none == 'v1'"))
    XCTAssertTrue(try evaluate("trigger.payload.tag == null && trigger.payload.none == null"))
    XCTAssertTrue(try evaluate("trigger.payload.branch != null"))
    XCTAssertTrue(try evaluate("(trigger.payload.tag ?? 'v1') == 'v1'"))
    XCTAssertFalse(try evaluate("trigger.payload.tag != null && trigger.payload.tag == 'v1'"))
    XCTAssertTrue(try evaluate("trigger.payload.tag == null || trigger.payload.tag == 'v1'"))
  }

  func testValuesOfDifferentKindsCannotBeCompared() {
    for condition in [
      "trigger.payload.branch == 1", "trigger.payload.branch != 1", "trigger.payload.branch < 1",
      "steps.a.json.ok == 'false'", "trigger.payload.labels contains 1", "steps.a.json contains 1",
      "trigger.payload.branch",
    ] {
      XCTAssertThrowsError(try evaluate(condition), condition) {
        XCTAssertTrue($0 is ExpressionValueError, "\(condition): \($0)")
      }
    }
  }

  func testConditionsNestUpTo32Levels() throws {
    XCTAssertTrue(try evaluate(String(repeating: "!", count: 32) + "true"))
    XCTAssertThrowsError(try evaluate(String(repeating: "!", count: 33) + "true"))
    XCTAssertThrowsError(try evaluate(String(repeating: "(", count: 100_000)))
    let fallback = "trigger.payload.tag ?? "
    XCTAssertTrue(try evaluate(String(repeating: fallback, count: 32) + "true"))
    XCTAssertThrowsError(try evaluate(String(repeating: fallback, count: 33) + "true"))
  }
}
