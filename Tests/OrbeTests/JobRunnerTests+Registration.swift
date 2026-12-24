import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ジョブ・カレンダー・リソースの登録と削除の検査と、ドライラン。
///
/// 壊れると何が起きるか: 使うものが無くて起動しないジョブが、登録できたように見える。使われているカレンダーを消すと、使っていたジョブが、
/// 気づかれないまま起動しなくなる。
extension JobRunnerTests {
  // MARK: - 登録

  /// 無いと起動できないものは誤りにする。登録の無いリソースは、容量 1 として動くので、注意にとどめる。
  func testAJobIsRegisteredOnlyWhenEverythingItNeedsExists() throws {
    openRunner()
    let other = UUID()
    let job = try JobStoreTests.define(
      "job",
      [
        "resources": ["db"],
        "triggers": [
          JobStoreTests.schedule("s", calendar: "jp"),
          JobStoreTests.event("e").merging(["calendar": "us"]) { $1 },
          [
            "id": "c", "kind": "jobCompleted", "job": "upstream", "workspaceId": other.uuidString,
          ],
        ],
      ], steps: [Self.subjob("call", "callee")])

    XCTAssertThrowsError(try runner.setJob(job, in: Self.workspace, basedOn: nil)) { error in
      XCTAssertEqual(
        (error as? JobDefinitionError)?.issues.map(\.place).sorted(),
        [
          "steps[0].job", "triggers[0].calendar", "triggers[1].calendar", "triggers[2].workspaceId",
        ])
    }
    XCTAssertEqual(try runner.jobs(in: .all), [])

    for id in ["jp", "us"] {
      _ = try runner.setCalendar(JobStoreTests.calendar(id), basedOn: nil)
    }
    folders[other] = folders[Self.workspace]
    try register("upstream", steps: [Self.shell("a", "true")], in: other)
    try register("callee", ["resources": ["db"]], steps: [Self.shell("a", "true")])
    let first = try runner.setJob(job, in: Self.workspace, basedOn: nil)
    XCTAssertEqual(first.warnings.map(\.place), ["resources"])

    _ = try runner.setResource(Self.resource("db", 1), basedOn: nil)
    let second = try runner.setJob(job, in: Self.workspace, basedOn: first.version)
    XCTAssertEqual(second.warnings, [])
  }

  /// 空きを待っている実行は、ほかに何も起きなくても始まる。
  func testRaisingACapacityStartsTheRunsWaitingForIt() throws {
    openRunner()
    let gate = try CommandGate()
    let version = try runner.setResource(Self.resource("db", 1), basedOn: nil)
    var waiting: [String: UUID] = [:]
    for name in ["db", "gpu"] {
      try register(
        name, ["resources": [name], "concurrency": ["kind": "parallel", "limit": 2]],
        steps: [Self.shell("a", gate.wait)])
      _ = try start(name)
      waiting[name] = try start(name)
      XCTAssertEqual(try stored(XCTUnwrap(waiting[name])).status, .queued, "前提: \(name)")
    }

    _ = try runner.setResource(Self.resource("db", 2), basedOn: version)
    XCTAssertEqual(try stored(XCTUnwrap(waiting["db"])).status, .running)

    let bundle: JobFields = ["resources": [["name": "gpu", "capacity": 2]], "jobs": [JobFields]()]
    _ = try runner.importBundle(JobBundle(Self.json(bundle)), into: Self.workspace)
    XCTAssertEqual(try stored(XCTUnwrap(waiting["gpu"])).status, .running, "読み込みで加えた容量")
  }

  // MARK: - ドライラン

  /// 予定は、期間を区切って求めるので、区切りをまたいでも、抜けも重なりも無いこと。登録済みのジョブに加えた操作は反映しない。
  func testADryRunListsEveryStartOnceUpToTheLimitWithoutRegistering() throws {
    let now = JobStoreTests.hours(0)
    openRunner { now }
    let hourly: JobFields = [
      "id": "hourly", "kind": "schedule",
      "rule": ["kind": "interval", "minutes": 60, "from": "2027-01-15T00:00:00Z"],
    ]
    try register("job", ["triggers": [hourly]], steps: [Self.shell("a", "true")])
    let key = JobStoreTests.key("job")
    let next = PlannedRunKey(
      trigger: TriggerAddress(job: key, trigger: "hourly"), scheduledAt: JobStoreTests.hours(1))
    try runner.skip(next)
    let before = (try runner.jobs(in: .all), try listed().map(\.run))
    let definition = try Self.json([
      "id": "job", "triggers": [hourly], "steps": [Self.shell("b", "true")],
    ])
    let starts = (1...31 * 24).map { JobStoreTests.hours(Double($0)) }

    for (limit, expected) in [(starts.count, starts), (starts.count - 1, starts.dropLast())] {
      let result = try runner.dryRun(
        definition, in: Self.workspace, within: 31 * 24 * 3600, limit: limit)
      XCTAssertEqual(
        result.plannedRuns.runs.map(\.run), expected.map { PlannedRun(scheduledAt: $0) })
      XCTAssertEqual(result.plannedRuns.isTruncated, limit < starts.count, "\(limit)")
      XCTAssertEqual(result.currentVersion, before.0.first?.version)
    }

    XCTAssertEqual(try runner.jobs(in: .all), before.0)
    XCTAssertEqual(try listed().map(\.run), before.1)
  }

  // MARK: - 削除

  /// 拒否したときは、動いている実行も止めない。
  func testThingsInUseAreNotDeletedUntilNothingUsesThem() throws {
    openRunner()
    let gate = try CommandGate()
    let other = UUID()
    folders[other] = folders[Self.workspace]
    _ = try runner.setCalendar(JobStoreTests.calendar("jp"), basedOn: nil)
    try register("used", steps: [Self.shell("a", gate.wait)])
    try register(
      "caller", ["triggers": [JobStoreTests.schedule("s", calendar: "jp")]],
      steps: [Self.subjob("call", "used")])
    try runner.setEnabled(false, JobStoreTests.key("caller"))
    try register(
      "follower",
      [
        "triggers": [
          JobStoreTests.event("e").merging(["calendar": "jp"]) { $1 },
          [
            "id": "c", "kind": "jobCompleted", "job": "used",
            "workspaceId": Self.workspace.uuidString,
          ],
        ]
      ], steps: [Self.shell("a", "true")], in: other)
    let run = try start("used")
    let users = [JobStoreTests.key("caller"), JobKey(workspace: other, id: "follower")]
    let deletions: [(places: [String], delete: () throws -> Bool)] = [
      (["triggers[0].calendar", "triggers[0].calendar"], { try self.runner.deleteCalendar("jp") }),
      (["steps[0].job", "triggers[1].job"], { try self.runner.delete(JobStoreTests.key("used")) }),
    ]

    for (places, delete) in deletions {
      XCTAssertThrowsError(try delete()) { error in
        let lines = (error as? JobOperationError)?.reason.split(separator: "\n").dropFirst() ?? []
        XCTAssertEqual(lines.count, 2)
        for (line, (user, place)) in zip(lines, zip(users, places)) {
          for part in [user.id, user.workspace.uuidString, place] {
            XCTAssertTrue(line.contains(part), "\(part): \(line)")
          }
        }
      }
    }
    XCTAssertEqual(try runner.jobs(in: .all).count, 3)
    try gate.open()
    XCTAssertEqual(try ended(run).status, .succeeded)

    for user in users { XCTAssertTrue(try runner.delete(user)) }
    for (_, delete) in deletions { XCTAssertTrue(try delete()) }
  }

  /// 画面からワークスペースを削除する前の確認に出す件数。DB から求められないと 0 になり、確認が出ないまま、すべて消える。
  func testEveryJobThatRemovingAWorkspaceDeletesIsCounted() throws {
    openRunner()
    let other = UUID()
    folders[other] = folders[Self.workspace]
    for id in ["enabled", "disabled", "unreadable"] {
      try register(id, steps: [Self.shell("a", "true")])
    }
    try register("elsewhere", steps: [Self.shell("a", "true")], in: other)
    try runner.setEnabled(false, JobStoreTests.key("disabled"))
    try execute("UPDATE jobs SET definition_json = '{}' WHERE id = 'unreadable'")

    XCTAssertEqual(runner.jobCount(in: Self.workspace), 3)
  }
}

extension JobRunnerTests {
  nonisolated static func json(_ fields: JobFields) throws -> JSONValue {
    try JSONValue(json: JSONSerialization.data(withJSONObject: fields))
  }

  nonisolated static func resource(_ name: String, _ capacity: Int) throws -> JobResource {
    try JobResource(json(["name": name, "capacity": capacity]))
  }
}
