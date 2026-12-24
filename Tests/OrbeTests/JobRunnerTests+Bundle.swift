import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ジョブの書き出しと読み込み。
///
/// 壊れると何が起きるか: 別の Mac へ移したジョブが、元と違う動きをするか、一部だけ欠ける。読み込みが、ほかのジョブの使っているカレンダーを
/// 書き換える。
extension JobRunnerTests {
  /// 呼ぶ側が、呼ばれる側より先に並んでいても読み込める。もう一度読み込んでも、後から変えた有効と無効を元に戻さない。
  func testAnExportRecreatesEverythingItsJobsUse() throws {
    openRunner()
    for id in ["jp", "unused"] {
      _ = try runner.setCalendar(JobStoreTests.calendar(id), basedOn: nil)
      _ = try runner.setResource(Self.resource(id, 2), basedOn: nil)
    }
    try register("callee", ["resources": ["jp"]], steps: [Self.shell("a", "true")])
    try register(
      "a-caller", ["triggers": [JobStoreTests.schedule("s", calendar: "jp")]],
      steps: [Self.subjob("call", "callee")])
    try runner.setEnabled(false, JobStoreTests.key("callee"))
    let exported = try runner.exportBundle(of: Self.workspace)
    for id in ["a-caller", "callee"] { XCTAssertTrue(try runner.delete(JobStoreTests.key(id))) }
    for id in ["jp", "unused"] {
      XCTAssertTrue(try runner.deleteCalendar(id))
      XCTAssertTrue(try runner.deleteResource(id))
    }

    let added = try runner.importBundle(JobBundle(exported), into: Self.workspace)

    XCTAssertEqual(added.calendars.map(\.id), ["jp"])
    XCTAssertEqual(added.resources.map(\.id), ["jp"])
    XCTAssertEqual(try runner.exportBundle(of: Self.workspace), exported)

    try runner.setEnabled(true, JobStoreTests.key("callee"))
    let before = try runner.jobs(in: .all)
    let repeated = try runner.importBundle(JobBundle(exported), into: Self.workspace)
    let items = repeated.calendars + repeated.resources + repeated.jobs
    XCTAssertEqual(items.map(\.isAdded), [false, false, false, false])
    XCTAssertEqual(try runner.jobs(in: .all), before)
  }

  func testAnImportWithAnErrorOrDifferentContentChangesNothing() throws {
    openRunner()
    _ = try runner.setCalendar(JobStoreTests.calendar("jp"), basedOn: nil)
    _ = try runner.setResource(Self.resource("db", 1), basedOn: nil)
    try register("kept", steps: [Self.shell("a", "true")])
    let before = try registered()
    func job(_ id: String, _ step: JobFields) -> JobFields {
      ["definition": ["id": id, "steps": [step]]]
    }
    let new: JobFields = [
      "calendars": [["id": "new"]], "resources": [["name": "new", "capacity": 1]],
      "jobs": [job("new", Self.shell("a", "true"))],
    ]
    func adding(_ fields: [String: [JobFields]]) throws -> JobBundle {
      try JobBundle(
        Self.json(new.merging(fields) { ($0 as? [JobFields] ?? []) + ($1 as? [JobFields] ?? []) }))
    }

    let invalid = try adding(["jobs": [job("bad", Self.subjob("call", "missing"))]])
    XCTAssertThrowsError(try runner.importBundle(invalid, into: Self.workspace)) { error in
      XCTAssertEqual(
        (error as? JobDefinitionError)?.issues.map(\.place), ["jobs[1].definition.steps[0].job"])
    }
    XCTAssertEqual(try registered(), before)

    let different = try adding([
      "calendars": [["id": "jp"]], "resources": [["name": "db", "capacity": 2]],
      "jobs": [job("kept", Self.shell("a", "false"))],
    ])
    XCTAssertThrowsError(try runner.importBundle(different, into: Self.workspace)) { error in
      let items = (error as? JobBundleConflict)?.items ?? []
      XCTAssertEqual(items.count, 3)
      for (item, id) in zip(items, ["jp", "db", "kept"]) { XCTAssertTrue(item.contains(id), item) }
    }
    XCTAssertEqual(try registered(), before)
  }

  /// 登録したものの ID と版。
  private func registered() throws -> [String] {
    try runner.calendars().map { "\($0.id) \($0.version)" }
      + runner.resources().map { "\($0.name) \($0.version) \($0.capacity)" }
      + runner.jobs(in: .all).map { "\($0.key.id) \($0.version)" }
  }
}
