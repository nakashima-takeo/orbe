import Foundation
import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

final class JobGuideTests: OrbeTestCase {
  private struct OmittedChoices {
    let told: [String]
    let omitting: JobFields
    let writing: [(String) -> JobFields]
  }

  private struct Place {
    let path: String
    let explained: [String]
    let elsewhere: [String: [String]]
    let define: (JobFields) -> JobFields

    init(
      _ path: String, _ explained: [String], elsewhere: [String: [String]] = [:],
      _ define: @escaping (JobFields) -> JobFields
    ) {
      self.path = path
      self.explained = explained
      self.elsewhere = elsewhere
      self.define = define
    }
  }

  private static var harnessPolicies: String {
    get throws { try explanation(of: "harness", in: "ステップ") }
  }
  private static var stepConditions: String {
    get throws { try line("ステップ", "on は") + line("ステップ", "join は") }
  }
  private static var weekdays: String { get throws { try line("書式", "曜日は") } }

  func testTheGuideNamesEveryFieldAndChoiceOfAJob() throws {
    try check(
      Place("", Self.lines("ジョブ"), elsewhere: ["harness": [Self.harnessPolicies]]) { $0 })
    try check(Place("params.x", [Self.line("ジョブ", "params は")]) { ["params": ["x": $0]] })
  }

  func testTheGuideNamesEveryFieldAndChoiceOfEachStep() throws {
    let common = try [Self.line("ステップ", "どれも"), Self.stepConditions]
    for kind in try kinds("steps[0]", { ["steps": [$0]] }) {
      let explained = try common + [Self.explanation(of: kind, in: "ステップ")]
      try check(Place("steps[0]", explained) { ["steps": [$0.with("kind", kind)]] })
    }
  }

  func testTheGuideNamesEveryFieldAndChoiceOfEachTrigger() throws {
    let section = "きっかけ triggers"
    let common = try Self.line(section, "どれも")
    for kind in try kinds("triggers[0]", { ["triggers": [$0]] }) {
      let more =
        kind == "schedule" ? ["rule は", "onClosedDay は", "misfire は"] : ["schedule 以外には"]
      let place = try Place(
        "triggers[0]",
        [common, Self.explanation(of: kind, in: section)] + more.map { try Self.line(section, $0) },
        elsewhere: [
          "on": kind == "jobCompleted" ? [Self.stepConditions] : [], "weekdays": [Self.weekdays],
        ]
      ) { ["triggers": [$0.with("kind", kind)]] }
      try check(place)
    }
  }

  func testTheGuideNamesEveryFieldAndChoiceOfACalendar() throws {
    let place = try Place(
      "", Self.lines("カレンダー"), elsewhere: ["closedWeekdays": [Self.weekdays]]
    ) { $0 }
    try check(place, read: Self.calendarIssues)
  }

  func testTheGuideTellsWhatOmittingAChoiceMeans() throws {
    func omitted(_ line: String) -> [String] {
      line.matches(of: #/([A-Za-z]+)"?\}?（省略時/#).map { String($0.output.1) }
    }
    func steps(_ more: JobFields = [:]) -> JobFields {
      let last = JobStoreTests.command("b", ["dependsOn": ["a"]].merging(more) { $1 })
      return ["steps": [JobStoreTests.command("a"), last]]
    }
    let weekly: JobFields = ["kind": "weekly", "weekdays": ["mon"], "at": ["09:00"]]
    func schedule(_ more: JobFields = [:], rule: JobFields = [:]) -> JobFields {
      let trigger: JobFields = [
        "id": "t", "kind": "schedule", "calendar": "c", "rule": weekly.merging(rule) { $1 },
      ]
      return ["triggers": [trigger.merging(more) { $1 }]]
    }
    let cases = try [
      OmittedChoices(
        told: omitted(Self.line("ジョブ", "params は")), omitting: ["params": ["x": JobFields()]],
        writing: [{ ["params": ["x": ["type": $0]]] }]),
      OmittedChoices(
        told: omitted(Self.line("ジョブ", "cleanup は")),
        omitting: ["location": ["kind": "worktree"]],
        writing: [{ ["location": ["kind": "worktree", "cleanup": $0]] }]),
      OmittedChoices(
        told: omitted(Self.line("ジョブ", "concurrency は")), omitting: [:],
        writing: [{ ["concurrency": ["kind": $0]] }]),
      OmittedChoices(
        told: omitted(Self.line("ジョブ", "notify は")), omitting: [:], writing: [{ ["notify": $0] }]),
      OmittedChoices(
        told: omitted(Self.stepConditions), omitting: steps(),
        writing: [{ steps(["on": $0]) }, { steps(["join": $0]) }]),
      OmittedChoices(
        told: omitted(Self.line("きっかけ triggers", "onClosedDay は")), omitting: schedule(),
        writing: [{ schedule(rule: ["onClosedDay": $0]) }]),
      OmittedChoices(
        told: omitted(Self.line("きっかけ triggers", "misfire は")), omitting: schedule(),
        writing: [{ schedule(["misfire": ["kind": $0]]) }]),
    ]

    XCTAssertEqual(
      cases.flatMap(\.told), JobGuide.sections.flatMap(\.lines).flatMap(omitted), "照らしていない既定がある")
    for choices in cases {
      XCTAssertEqual(choices.told.count, choices.writing.count, "\(choices.told)")
      let base = try Self.values(of: JobStoreTests.define("job", choices.omitting))
      for (value, write) in zip(choices.told, choices.writing) {
        XCTAssertEqual(try Self.values(of: JobStoreTests.define("job", write(value))), base, value)
      }
    }
  }

  private static func values(of job: JobDefinition) -> String {
    "\(job.params) \(job.triggers) \(job.location as Any) \(job.concurrency) \(job.notify)"
      + " \(job.steps)"
  }

  private static func lines(_ section: String) -> [String] {
    JobGuide.sections.first { $0.title == section }?.lines ?? []
  }

  private static func line(_ section: String, _ start: String) throws -> String {
    try XCTUnwrap(
      lines(section).first { $0.hasPrefix(start) }, "\(section): 「\(start)」で始まる行が無い")
  }

  private static func explanation(of kind: String, in section: String) throws -> String {
    let parts = lines(section).flatMap { $0.components(separatedBy: "kind: ").dropFirst() }
    let part = parts.first { $0.hasPrefix(kind + " ") }
    return String(try XCTUnwrap(part, "\(section): kind: \(kind) の説明が無い").dropFirst(kind.count))
  }

  private static func jobIssues(_ fields: JobFields) throws -> [JobDefinitionIssue] {
    let job: JobFields = ["id": "job", "steps": [JobStoreTests.command("a")]]
    let json = try JSONSerialization.data(withJSONObject: job.merging(fields) { $1 })
    do { _ = try JobDefinition(json: json) } catch let error as JobDefinitionError {
      return error.issues
    }
    return []
  }

  private static func calendarIssues(_ fields: JobFields) throws -> [JobDefinitionIssue] {
    let calendar: JobFields = ["id": "calendar"]
    let json = try JSONSerialization.data(withJSONObject: calendar.merging(fields) { $1 })
    do { _ = try JobCalendarDefinition(json: json) } catch let error as JobDefinitionError {
      return error.issues
    }
    return []
  }

  private func names(
    _ label: String, at path: String, in issues: [JobDefinitionIssue]
  ) -> [String]? {
    issues.first { $0.place == path && $0.reason.contains("(\(label) ") }.map {
      $0.reason.components(separatedBy: "(\(label) ")[1].dropLast()
        .components(separatedBy: ", ")
    }
  }

  private func kinds(
    _ path: String, _ define: (JobFields) -> JobFields
  ) throws -> [String] {
    let issues = try Self.jobIssues(define(["id": "x", "kind": "unknown"]))
    return try XCTUnwrap(names("one of", at: "\(path).kind", in: issues))
  }

  private func check(
    _ place: Place, read: (JobFields) throws -> [JobDefinitionIssue] = jobIssues
  ) throws {
    func join(_ key: String) -> String { place.path.isEmpty ? key : "\(place.path).\(key)" }
    func assertNamed(_ names: [String], _ lines: [String], _ path: String) {
      let words = Set(lines.flatMap { $0.matches(of: #/[A-Za-z0-9_]+/#) }.map { String($0.output) })
      for name in names {
        XCTAssertTrue(words.contains(name), "\(path): \(name) が説明に無い")
      }
    }

    let unknown = try read(place.define(["unknown": 1]))
    let fields = try XCTUnwrap(
      names("accepted:", at: join("unknown"), in: unknown), "\(place.path): \(unknown)")
    assertNamed(fields, place.explained, place.path)
    for field in fields where field != "kind" {
      let path = join(field)
      let explained = place.explained + (place.elsewhere[field] ?? [])
      for (value, position) in [("unknown", path), (["unknown"], "\(path)[0]")] as [(Any, String)] {
        let issues = try read(place.define([field: value]))
        assertNamed(names("one of", at: position, in: issues) ?? [], explained, path)
      }
      let nested = Place(path, explained, elsewhere: place.elsewhere) { value in
        place.define([field: value])
      }
      let choices = names(
        "one of", at: "\(path).kind", in: try read(nested.define(["kind": "unknown"])))
      if let choices {
        assertNamed(choices, explained, "\(path).kind")
        for kind in choices {
          try check(
            Place(path, explained, elsewhere: place.elsewhere) {
              nested.define($0.with("kind", kind))
            }, read: read)
        }
      } else if try names(
        "accepted:", at: "\(path).unknown", in: read(nested.define(["unknown": 1])))
        != nil
      {
        try check(nested, read: read)
      }
    }
  }
}

extension JobFields {
  fileprivate func with(_ key: String, _ value: Any) -> JobFields { merging([key: value]) { $1 } }
}
