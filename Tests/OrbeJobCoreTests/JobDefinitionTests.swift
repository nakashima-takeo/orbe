import OrbeJobCore
import XCTest

/// ジョブの定義——JSON に書いた内容の読み取り、書き出し、検証。
///
/// 壊れると何が起きるか。登録済みの定義が読めなくなる、または書いた内容と違う動きをする。書き出した定義の内容が変わる。
/// 効かない指定や成り立たない条件が登録され、書き手が気づかないまま、後続のステップがスキップされ続ける。
final class JobDefinitionTests: XCTestCase {
  func testADefinitionIsWrittenBackAsReceived() throws {
    let json = Data(
      """
      {
        "id": "nightly-fix", "name": "夜間テストと修正",
        "params": {
          "branch": { "default": "main" },
          "issue": { "type": "number", "default": 1234567890123456789 }
        },
        "triggers": [
          { "id": "night", "kind": "schedule", "calendar": "jp-business",
            "rule": { "kind": "weekly", "weekdays": ["mon", "thu"], "at": ["22:00"] } },
          { "id": "pushed", "kind": "customEvent", "event": "git-pushed",
            "when": "trigger.payload.branch == 'main'", "cooldownSeconds": 600 }
        ],
        "location": { "kind": "worktree" }, "resources": [],
        "steps": [
          { "id": "test", "kind": "command", "shell": "npm test 2>&1", "allowFailure": true },
          { "id": "fix", "kind": "harness", "dependsOn": ["test"], "on": "failed",
            "prompt": "直してください。\\n{{steps.test.output}}" },
          { "id": "publish", "kind": "subjob", "dependsOn": ["fix"], "job": "open-pr",
            "params": { "draft": false, "ratio": 0.1, "labels": ["ci", "{{params.branch}}"] } }
        ]
      }
      """.utf8)
    let written = try JobDefinition(json: json).json
    XCTAssertEqual(
      try JSONSerialization.jsonObject(with: written) as? NSDictionary,
      try JSONSerialization.jsonObject(with: json) as? NSDictionary)
    // 整数を小数と比べると下の桁の違いが分からないので、文字列でも確かめる。
    let text = try XCTUnwrap(String(bytes: written, encoding: .utf8))
    XCTAssertTrue(text.contains("1234567890123456789"), text)
  }

  func testOmittedFieldsTakeTheirDefaults() throws {
    let job = try Fixture.define(
      Fixture.job(
        [
          "params": ["branch": ["default": "main"]],
          "location": ["kind": "worktree"],
          "triggers": [
            Fixture.trigger("hourly", "schedule", ["rule": Self.hourly]),
            Fixture.trigger("built", "jobCompleted", ["job": "build"]),
          ],
        ], steps: [Fixture.command("a"), Fixture.command("b", ["dependsOn": ["a"]])]))

    XCTAssertEqual(job.location, .worktree(base: nil, cleanup: .removeOnSuccess))
    XCTAssertEqual(job.concurrency, .skip)
    XCTAssertEqual(job.notify, .onFailure)
    XCTAssertEqual(job.params["branch"]?.type, .string)
    XCTAssertEqual(job.schedules.map(\.misfire), [.coalesceLatest])
    XCTAssertEqual(
      job.schedules.map(\.schedule.rule),
      [.dates(.cron(try CronExpression("0 * * * *")), onClosedDay: .skip)])
    XCTAssertEqual(
      job.events.map(\.source), [.jobCompleted(job: "build", workspace: nil, on: .succeeded)])
    XCTAssertEqual(job.steps[1].join, .all)
    XCTAssertEqual(job.steps[1].on, .succeeded)
    XCTAssertFalse(job.steps[1].allowFailure)
  }

  func testEachScheduleNotationMeansTheRuleItDescribes() throws {
    let morning: Set = [TimeOfDay("09:00")]
    let rules: [(Fields, JobSchedule.Rule)] = [
      (["kind": "everyBusinessDay", "at": ["09:00"]], .businessDays(.every, at: morning)),
      (["kind": "nthBusinessDay", "nth": 3, "at": ["09:00"]], .businessDays(.nth(3), at: morning)),
      (["kind": "lastBusinessDay", "at": ["09:00"]], .businessDays(.last, at: morning)),
      (
        [
          "kind": "weekly", "weekdays": ["sun", "mon", "sat"], "at": ["09:00"],
          "onClosedDay": "nextBusinessDay",
        ],
        .dates(.weekly([.sunday, .monday, .saturday], at: morning), onClosedDay: .nextBusinessDay)
      ),
      (
        [
          "kind": "monthly", "days": [1, 15], "at": ["02:00", "14:30"],
          "onClosedDay": "previousBusinessDay",
        ],
        .dates(
          .monthly(days: [1, 15], at: [TimeOfDay("02:00"), TimeOfDay("14:30")]),
          onClosedDay: .previousBusinessDay)
      ),
      (
        ["kind": "cron", "expression": "0 9 1 * *", "onClosedDay": "runAnyway"],
        .dates(.cron(try CronExpression("0 9 1 * *")), onClosedDay: .runAnyway)
      ),
      (
        [
          "kind": "interval", "minutes": 90, "from": "2026-12-23T09:00:00+09:00",
          "onClosedDay": "skip",
        ], .interval(minutes: 90, from: Fixture.date("2026-12-23 09:00"), onClosedDay: .skip)
      ),
    ]
    for (fields, expected) in rules {
      let job = try Fixture.define(
        Fixture.job([
          "triggers": [Fixture.trigger("t", "schedule", ["calendar": "office", "rule": fields])]
        ]))
      XCTAssertEqual(job.schedules.map(\.schedule.rule), [expected], "\(fields)")
      XCTAssertEqual(job.schedules.map(\.calendar), ["office"])
    }

    let policies: [(Fields, MisfirePolicy)] = [
      (["kind": "skip"], .skip), (["kind": "coalesceLatest"], .coalesceLatest),
      (["kind": "within", "seconds": 600], .within(seconds: 600)),
      (["kind": "catchUpAll"], .catchUpAll),
    ]
    for (fields, expected) in policies {
      let trigger = Fixture.trigger("t", "schedule", ["rule": Self.hourly, "misfire": fields])
      let job = try Fixture.define(Fixture.job(["triggers": [trigger]]))
      XCTAssertEqual(job.schedules.map(\.misfire), [expected], "\(fields)")
    }
  }

  func testEventTriggersKeepWhatToWatchAndWhenToHoldBack() throws {
    let other = "11111111-2222-3333-4444-555555555555"
    let job = try Fixture.define(
      Fixture.job([
        "triggers": [
          Fixture.trigger(
            "saved", "fileWatch",
            [
              "paths": ["Sources"], "exclude": ["*.log"], "calendar": "office",
              "activeHours": ["from": "22:00", "to": "06:00"], "debounceSeconds": 5,
              "cooldownSeconds": 600,
            ]),
          Fixture.trigger(
            "changed", "watchCommand",
            [
              "command": "git", "args": ["rev-parse", "HEAD"], "intervalSeconds": 60,
              "timeoutSeconds": 10, "on": "outputChanged",
            ]),
          Fixture.trigger(
            "pushed", "customEvent",
            ["event": "git-pushed", "when": "trigger.payload.branch == 'main'"]),
          Fixture.trigger(
            "built", "jobCompleted", ["job": "build", "workspaceId": other, "on": "failed"]),
        ]
      ]))

    XCTAssertEqual(job.triggers.map(\.id), ["saved", "changed", "pushed", "built"])
    XCTAssertEqual(job.events[0].source, .fileWatch(paths: ["Sources"], exclude: ["*.log"]))
    let gate = job.events[0].gate
    XCTAssertEqual(gate.calendar, "office")
    XCTAssertEqual(gate.activeHours?.from, TimeOfDay("22:00"))
    XCTAssertEqual(gate.activeHours?.to, TimeOfDay("06:00"))
    XCTAssertEqual(gate.debounceSeconds, 5)
    XCTAssertEqual(gate.cooldownSeconds, 600)
    guard
      case .watchCommand(_, intervalSeconds: 60, timeoutSeconds: 10, on: .outputChanged) =
        job.events[1].source
    else { return XCTFail("\(job.events[1].source)") }
    XCTAssertEqual(job.events[2].source, .customEvent("git-pushed"))
    let otherBranch = JobValues(
      triggerKind: .customEvent, payload: .object(["branch": .string("fix")]))
    XCTAssertEqual(try job.events[2].gate.when?.evaluate(otherBranch), false)
    XCTAssertEqual(
      job.events[3].source,
      .jobCompleted(job: "build", workspace: UUID(uuidString: other), on: .failed)
    )
  }

  func testStepsKeepHowToRunAndWhenToStop() throws {
    let job = try Fixture.define(
      Fixture.job(
        [
          "harness": ["approvalPolicy": "auto"], "concurrency": ["kind": "parallel", "limit": 3],
          "location": ["kind": "worktree", "base": "develop", "cleanup": "keep"],
          "waitTimeoutSeconds": 900,
        ],
        steps: [
          Fixture.command(
            "a",
            [
              "cwd": "app", "timeoutSeconds": 1800, "idleTimeoutSeconds": 120,
              "retry": ["count": 2, "delaySeconds": 30], "resources": ["simulator"],
              "allowFailure": true,
            ]),
          Fixture.harness(
            "b",
            [
              "dependsOn": ["a"], "join": "any", "on": "any", "skill": "review", "role": "reviewer",
              "cli": "claude", "model": "opus", "approvalPolicy": "never",
              "interactionPolicy": "wait", "interactionTimeoutSeconds": 7200,
            ]),
          Fixture.harness("c", ["dependsOn": ["b"], "continueFrom": "b"]),
        ]))

    XCTAssertEqual(job.harness.approval, .auto)
    XCTAssertEqual(job.concurrency, .parallel(limit: 3))
    XCTAssertEqual(job.location, .worktree(base: "develop", cleanup: .keep))
    XCTAssertEqual(job.waitTimeoutSeconds, 900)
    XCTAssertEqual(job.steps[0].timeoutSeconds, 1800)
    XCTAssertEqual(job.steps[0].resources, ["simulator"])
    XCTAssertTrue(job.steps[0].allowFailure)
    guard case .command(let command) = job.steps[0].action,
      case .harness(let harness) = job.steps[1].action,
      case .harness(let continued) = job.steps[2].action
    else { return XCTFail("\(job.steps)") }
    XCTAssertEqual(command.commandLine.program, .shell("true"))
    XCTAssertEqual(command.commandLine.cwd, "app")
    XCTAssertEqual(command.idleTimeoutSeconds, 120)
    XCTAssertEqual(command.retry?.count, 2)
    XCTAssertEqual(command.retry?.delaySeconds, 30)
    XCTAssertEqual(job.steps[1].join, .any)
    XCTAssertEqual(job.steps[1].on, .any)
    XCTAssertEqual(harness.skill, "review")
    XCTAssertEqual(harness.role, "reviewer")
    XCTAssertEqual(harness.cli, .claude)
    XCTAssertEqual(harness.model, "opus")
    XCTAssertEqual(harness.policies.approval, .never)
    XCTAssertEqual(harness.policies.interaction, .wait)
    XCTAssertEqual(harness.policies.interactionTimeoutSeconds, 7200)
    XCTAssertEqual(continued.continueFrom, "b")
  }

  private static let hourly: Fields = ["kind": "cron", "expression": "0 * * * *"]
}

extension JobDefinition {
  fileprivate var schedules: [ScheduleTrigger] {
    triggers.compactMap {
      guard case .schedule(let schedule) = $0.source else { return nil }
      return schedule
    }
  }

  fileprivate var events: [(source: EventSource, gate: EventGate)] {
    triggers.compactMap {
      guard case .event(let source, let gate) = $0.source else { return nil }
      return (source, gate)
    }
  }
}
