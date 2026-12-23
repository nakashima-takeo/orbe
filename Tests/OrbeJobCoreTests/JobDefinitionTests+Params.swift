import OrbeJobCore
import XCTest

/// 起動する側が渡したパラメータの値の、宣言した型への変換と、不足の検出。
extension JobDefinitionTests {
  private static let params: Fields = [
    "branch": ["default": "main"], "name": Fields(), "count": ["type": "number", "default": 5],
    "draft": ["type": "boolean", "default": true], "labels": ["type": "array", "default": []],
  ]

  func testGivenValuesBecomeTheDeclaredTypes() throws {
    let job = try Fixture.define(Fixture.job(["params": Self.params]))
    XCTAssertEqual(
      try job.resolveParams([
        "name": .number(42), "count": .string("42"), "draft": .string("false"),
        "labels": .string("[\"ci\"]"),
      ]),
      [
        "branch": .string("main"), "name": .string("42"), "count": .number(42),
        "draft": .bool(false), "labels": .array([.string("ci")]),
      ])
  }

  func testValuesThatDoNotFitAreAllReturnedAtOnce() throws {
    let job = try Fixture.define(Fixture.job(["params": Self.params]))
    XCTAssertThrowsError(
      try job.resolveParams([
        "brnch": .string("main"), "count": .string("many"), "draft": .number(1), "labels": .null,
      ])
    ) {
      XCTAssertEqual(
        Set(($0 as? JobDefinitionError)?.issues.map(\.place) ?? []),
        ["params.brnch", "params.name", "params.count", "params.draft", "params.labels"])
    }
  }

  func testDefaultsMustFitTheDeclaredType() throws {
    let params: Fields = [
      "count": ["type": "number", "default": "5"], "name": ["default": NSNull()],
    ]
    XCTAssertEqual(
      Set(try Fixture.places(Fixture.job(["params": params]))),
      ["params.count.default", "params.name.default"])
    // 型が読めなければ、値が合うかどうかも分からない。
    XCTAssertEqual(
      try Fixture.places(Fixture.job(["params": ["count": ["type": "integer", "default": 5]]])),
      ["params.count.type"])
  }
}
