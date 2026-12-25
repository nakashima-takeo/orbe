import Foundation
import OrbeJobCore
import XCTest

typealias Fields = [String: Any]

extension Fixture {
  static func job(_ fields: Fields = [:], steps: [Fields] = [command("a")]) -> Fields {
    ["id": "job", "steps": steps].merging(fields) { $1 }
  }

  static func command(_ id: String, _ fields: Fields = [:]) -> Fields {
    ["id": id, "kind": "command", "shell": "true"].merging(fields) { $1 }
  }

  static func program(_ id: String, _ name: String, _ args: [Any], _ fields: Fields = [:]) -> Fields
  {
    ["id": id, "kind": "command", "command": name, "args": args].merging(fields) { $1 }
  }

  static func harness(_ id: String, _ fields: Fields = [:]) -> Fields {
    ["id": id, "kind": "harness", "prompt": "review"].merging(fields) { $1 }
  }

  static func subjob(_ id: String, _ job: String, _ fields: Fields = [:]) -> Fields {
    ["id": id, "kind": "subjob", "job": job].merging(fields) { $1 }
  }

  static func trigger(_ id: String, _ kind: String, _ fields: Fields) -> Fields {
    ["id": id, "kind": kind].merging(fields) { $1 }
  }

  static func jobEnding(with step: Fields) -> Fields {
    let params: Fields = [
      "text": ["default": "v"], "count": ["type": "number", "default": 1],
      "config": ["type": "object", "default": Fields()],
    ]
    return job(
      ["params": params], steps: [command("a"), harness("h"), subjob("s", "other"), step])
  }

  static func define(_ fields: Fields) throws -> JobDefinition {
    try JobDefinition(json: JSONSerialization.data(withJSONObject: fields))
  }

  static func issues(_ fields: Fields) throws -> [JobDefinitionIssue] {
    do {
      _ = try define(fields)
      return []
    } catch let error as JobDefinitionError { return error.issues }
  }

  static func places(_ fields: Fields) throws -> [String] { try issues(fields).map(\.place) }
}

extension XCTestCase {
  func assertStepsRejected(
    _ steps: [(Fields, String)], file: StaticString = #filePath, line: UInt = #line
  ) throws {
    for (step, place) in steps {
      XCTAssertEqual(
        try Fixture.places(Fixture.jobEnding(with: step)), ["steps[3]\(place)"], "\(step)",
        file: file, line: line)
    }
  }
}
