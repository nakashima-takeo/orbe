import OrbeJobCore
import XCTest

extension JobDefinitionTests {
  func testAllMistakesAreReturnedAtOnce() throws {
    let issues = try Fixture.issues(
      Fixture.job(
        [
          "name": NSNull(), "notify": "sometimes", "owner": "me",
          "triggers": [
            Fixture.trigger(
              "t", "customEvent", ["event": "e", "activeHours": ["from": "9:00", "to": "24:00"]])
          ],
        ],
        steps: [
          ["id": "a", "kind": "script", "run": "npm test"],
          Fixture.command("b", ["timeoutSeconds": "60", "when": "1 +"]),
          Fixture.command("c", ["dependsOn": ["a"], "dependson": ["a"]]),
        ]))
    XCTAssertEqual(
      Set(issues.map(\.place)),
      [
        "name", "notify", "owner", "triggers[0].activeHours.from", "triggers[0].activeHours.to",
        "steps[0].kind", "steps[1].timeoutSeconds", "steps[1].when", "steps[2].dependson",
      ])
    let unknown = try XCTUnwrap(issues.first { $0.place == "steps[2].dependson" })
    XCTAssertTrue(unknown.reason.contains("dependsOn"), unknown.reason)
  }

  func testEveryDocumentedSpellingIsAccepted() throws {
    func after(_ fields: Fields) -> Fields {
      Fixture.job(steps: [
        Fixture.command("a"), Fixture.command("b", fields.merging(["dependsOn": ["a"]]) { $1 }),
      ])
    }
    func harness(_ field: String, _ value: String) -> Fields {
      Fixture.job(steps: [Fixture.harness("a", [field: value])])
    }
    let spellings: [([String], (String) -> Fields)] = [
      (
        ["string", "number", "boolean", "array", "object"],
        { Fixture.job(["params": ["x": ["type": $0]]]) }
      ),
      (["workspace", "worktree"], { Fixture.job(["location": ["kind": $0]]) }),
      (
        ["removeOnSuccess", "removeAlways", "keep"],
        { Fixture.job(["location": ["kind": "worktree", "cleanup": $0]]) }
      ),
      (["skip", "queue", "cancelPrevious"], { Fixture.job(["concurrency": ["kind": $0]]) }),
      (["onFailure", "waitingOnly", "always", "none"], { Fixture.job(["notify": $0]) }),
      (["all", "any", "allSettled"], { after(["join": $0]) }),
      (["succeeded", "failed", "any"], { after(["on": $0]) }),
      (["claude", "codex", "agy"], { harness("cli", $0) }),
      (["ask", "auto", "never"], { harness("approvalPolicy", $0) }),
      (["wait", "fail"], { harness("interactionPolicy", $0) }),
      (
        ["outputChanged", "succeeded"],
        {
          let fields: Fields = ["shell": "ls", "intervalSeconds": 60, "on": $0]
          return Fixture.job(["triggers": [Fixture.trigger("t", "watchCommand", fields)]])
        }
      ),
    ]
    for (values, define) in spellings {
      for value in values { XCTAssertEqual(try Fixture.issues(define(value)), [], value) }
    }
  }

  func testValuesOutsideTheFormatAreRejected() throws {
    try assertStepsRejected([
      (Fixture.command("b", ["timeoutSeconds": 0]), ".timeoutSeconds"),
      (Fixture.command("b", ["timeoutSeconds": 1.5]), ".timeoutSeconds"),
      (Fixture.command("b", ["resources": ["-x"]]), ".resources[0]"),
      (Fixture.command("b", ["resources": ["a b"]]), ".resources[0]"),
      (Fixture.command(String(repeating: "x", count: 65)), ".id"),
      (Fixture.program("b", "npm test", []), ".command"),
      (Fixture.program("b", "~/bin/check", []), ".command"),
      (Fixture.command("b", ["cwd": "~"]), ".cwd"),
      (Fixture.command("b", ["cwd": "~/repo"]), ".cwd"),
      (["id": "b", "kind": "command"], ""),
      (Fixture.command("b", ["command": "ls"]), ""),
      (["id": "b", "kind": "harness"], ".prompt"),
    ])
    let start = "2026-12-23T09:00:00+09:00"
    let rules: [(Fields, String)] = [
      (["kind": "cron", "expression": "0 9 31 2 *"], "expression"),
      (["kind": "weekly", "weekdays": [], "at": ["09:00"]], "weekdays"),
      (["kind": "weekly", "weekdays": ["mon"], "at": []], "at"),
      (["kind": "monthly", "days": [32], "at": ["09:00"]], "days[0]"),
      (["kind": "nthBusinessDay", "nth": 0, "at": ["09:00"]], "nth"),
      (["kind": "interval", "minutes": 0, "from": start], "minutes"),
      (["kind": "interval", "minutes": 60, "from": "2026-12-23T09:00:00"], "from"),
      (
        ["kind": "interval", "minutes": 90, "from": start, "onClosedDay": "nextBusinessDay"],
        "onClosedDay"
      ),
    ]
    try assertTriggersRejected(
      rules.map { (["kind": "schedule", "calendar": "office", "rule": $0], ".rule.\($1)") })
    try assertTriggersRejected([
      (
        ["kind": "watchCommand", "shell": "ls", "intervalSeconds": 9, "on": "succeeded"],
        ".intervalSeconds"
      ),
      (
        ["kind": "watchCommand", "command": "~/bin/x", "intervalSeconds": 60, "on": "succeeded"],
        ".command"
      ),
      (
        [
          "kind": "schedule", "cooldownSeconds": 60,
          "rule": ["kind": "cron", "expression": "0 9 * * *"],
        ],
        ".cooldownSeconds"
      ),
    ])
    XCTAssertEqual(
      try Fixture.places(Fixture.job(["concurrency": ["kind": "parallel", "limit": 1]])),
      ["concurrency.limit"])
    XCTAssertEqual(try Fixture.places(Fixture.job(steps: [])), ["steps"])
    XCTAssertEqual(
      try Fixture.places(
        Fixture.job(steps: [
          Fixture.command(String(repeating: "x", count: 64)),
          Fixture.program("b", "/Applications/My Tool.app/run", ["~/x"], ["cwd": "./~"]),
        ])), [])
  }

  func testATimeThatDoesNotExistIsNotReadAsAnotherTime() throws {
    try assertTriggersRejected(
      ["2026-02-30T09:00:00+09:00", "2026-12-23T25:00:00+09:00", "2026-12-23T09:00:00+09:60"].map {
        (
          ["kind": "schedule", "rule": ["kind": "interval", "minutes": 60, "from": $0]],
          ".rule.from"
        )
      })
  }

  func testJSONNestedDeeperThan64LevelsIsRejected() throws {
    func define(_ levels: Int) throws -> JobDefinition {
      let list = String(repeating: "[", count: levels) + String(repeating: "]", count: levels)
      return try JobDefinition(
        json: Data(
          """
          {"id": "a", "params": {"x": {"type": "array", "default": \(list)}},
           "steps": [{"id": "a", "kind": "command", "shell": "true"}]}
          """.utf8))
    }
    XCTAssertNoThrow(try define(61))
    XCTAssertThrowsError(try define(62))
    let unclosed = String(repeating: "[", count: 513)
    XCTAssertThrowsError(try JobDefinition(json: Data(unclosed.utf8)))
    let closing = String(repeating: "]", count: 513)
    XCTAssertThrowsError(
      try JobDefinition(json: Data("[\"\(closing)\",\(unclosed.dropFirst())".utf8)))
    let text = "\"" + String(repeating: "[", count: 65)
    XCTAssertEqual(try Fixture.places(Fixture.job(["description": text])), [])
    let job = try Fixture.define(Fixture.job(["params": ["list": ["type": "array"]]]))
    XCTAssertThrowsError(try job.resolveParams(["list": .string(unclosed)]))
  }

  func testSettingsThatWouldHaveNoEffectAreRejected() throws {
    try assertStepsRejected([
      (Fixture.command("b", ["on": "failed"]), ".on"),
      (Fixture.command("b", ["join": "any"]), ".join"),
      (Fixture.command("b", ["dependsOn": [], "on": "failed"]), ".on"),
      (Fixture.command("b", ["dependsOn": ["a"], "join": "allSettled", "on": "failed"]), ".on"),
      (Fixture.command("b", ["args": ["-v"]]), ".args"),
      (Fixture.command("b", ["env": ["ORBE_JOB_OUTPUT": "/x"]]), ".env.ORBE_JOB_OUTPUT"),
      (Fixture.command("b", ["env": ["ORBE_JOB_ARTIFACTS": "/x"]]), ".env.ORBE_JOB_ARTIFACTS"),
      (Fixture.command("b", ["env": ["ORBE_JOB_WORKSPACE": "x"]]), ".env.ORBE_JOB_WORKSPACE"),
      (
        Fixture.command("b", ["timeoutSeconds": 60, "idleTimeoutSeconds": 60]),
        ".idleTimeoutSeconds"
      ),
      (Fixture.command("b", ["idleTimeoutSeconds": 24 * 60 * 60]), ".idleTimeoutSeconds"),
      (Fixture.harness("b", ["role": "reviewer"]), ".role"),
      (Fixture.harness("b", ["model": "opus"]), ".model"),
      (
        Fixture.harness("b", ["dependsOn": ["h"], "continueFrom": "h", "agent": "reviewer"]),
        ".agent"
      ),
      (Fixture.harness("b", ["cli": "claude", "effort": "high"]), ".effort"),
      (Fixture.harness("b", ["dependsOn": ["h"], "continueFrom": "h", "cli": "codex"]), ".cli"),
      (
        Fixture.harness("b", ["dependsOn": ["h"], "continueFrom": "h", "effort": "high"]),
        ".effort"
      ),
    ])
    XCTAssertEqual(
      try Fixture.places(Fixture.job(["harness": ["approvalPolicy": "auto"]])), ["harness"])
    XCTAssertEqual(
      try Fixture.places(
        Fixture.job(steps: [Fixture.command("a", ["args": [], "dependsOn": []])])), [])

    let nine: Fields = ["kind": "weekly", "weekdays": ["mon"], "at": ["09:00"]]
    try assertTriggersRejected([
      (
        ["kind": "schedule", "rule": nine.merging(["onClosedDay": "nextBusinessDay"]) { $1 }],
        ".rule.onClosedDay"
      ),
      (["kind": "schedule", "rule": ["kind": "everyBusinessDay", "at": ["09:00"]]], ".rule.kind"),
      (
        [
          "kind": "customEvent", "event": "e", "activeHours": ["from": "09:00", "to": "09:00"],
        ], ".activeHours.to"
      ),
    ])
  }

  func testAWaitTimeoutNeedsSomethingToWaitFor() throws {
    func places(_ fields: Fields, step: Fields = [:]) throws -> [String] {
      try Fixture.places(
        Fixture.job(
          fields.merging(["waitTimeoutSeconds": 60]) { $1 }, steps: [Fixture.command("a", step)]))
    }
    XCTAssertEqual(try places([:]), ["waitTimeoutSeconds"])
    XCTAssertEqual(try places(["concurrency": ["kind": "cancelPrevious"]]), [])
    XCTAssertEqual(try places(["resources": ["simulator"]]), [])
    XCTAssertEqual(try places([:], step: ["resources": ["simulator"]]), [])
    let nightly = Fixture.trigger(
      "nightly", "schedule",
      [
        "rule": ["kind": "cron", "expression": "0 22 * * *"], "misfire": ["kind": "catchUpAll"],
      ])
    XCTAssertEqual(try places(["triggers": [nightly]]), [], "すべて補完の回は、前の実行を待つ")
  }

  func testIDsInADefinitionDoNotRepeat() throws {
    let event: Fields = ["event": "e"]
    XCTAssertEqual(
      try Fixture.places(
        Fixture.job(
          [
            "triggers": [
              Fixture.trigger("t", "customEvent", event),
              Fixture.trigger("t", "customEvent", event),
            ]
          ], steps: [Fixture.command("a"), Fixture.command("b"), Fixture.command("a")])),
      ["triggers[1].id", "steps[2].id"])
  }

  func testParamsOfATriggeredJobNeedDefaults() throws {
    let params: Fields = ["branch": ["description": "対象のブランチ"], "limit": ["default": "5"]]
    XCTAssertEqual(try Fixture.places(Fixture.job(["params": params])), [])
    XCTAssertEqual(
      try Fixture.places(
        Fixture.job([
          "params": params, "triggers": [Fixture.trigger("t", "customEvent", ["event": "e"])],
        ])), ["params.branch"])
  }

  private func assertTriggersRejected(
    _ triggers: [(Fields, String)], file: StaticString = #filePath, line: UInt = #line
  ) throws {
    for (fields, place) in triggers {
      let trigger = fields.merging(["id": "t"]) { $1 }
      XCTAssertEqual(
        try Fixture.places(Fixture.job(["triggers": [trigger]])), ["triggers[0]\(place)"],
        "\(fields)", file: file, line: line)
    }
  }
}
