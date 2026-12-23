import OrbeJobCore
import XCTest

/// ステップのつながりと、条件式と埋め込みが参照するものの検証。
extension JobDefinitionTests {
  func testAStepUsesOnlyTheResultsItWaitsFor() throws {
    let value = "{{steps.a.status}}"
    let uses: [(Fields, String)] = [
      (Fixture.command("b", ["when": "steps.a.exitCode == 0"]), "when"),
      (Fixture.program("b", "echo", [value]), "args[0]"),
      (Fixture.command("b", ["env": ["STATUS": value]]), "env.STATUS"),
      (Fixture.harness("b", ["prompt": value]), "prompt"),
      (Fixture.subjob("b", "other", ["params": ["list": [value]]]), "params.list"),
    ]
    for (step, field) in uses {
      func places(waitingFor steps: [String]) throws -> [String] {
        let between = Fixture.command("between", ["dependsOn": ["a"]])
        let waiting = step.merging(["dependsOn": steps]) { $1 }
        return try Fixture.places(Fixture.job(steps: [Fixture.command("a"), between, waiting]))
      }
      XCTAssertEqual(try places(waitingFor: []), ["steps[2].\(field)"])
      XCTAssertEqual(try places(waitingFor: ["a"]), [], field)
      XCTAssertEqual(try places(waitingFor: ["between"]), [], field)
    }
    try assertStepsRejected([
      (Fixture.command("b", ["when": "steps.b.status == 'failed'"]), ".when"),
      (Fixture.command("b", ["when": "steps.missing.status == 'failed'"]), ".when"),
      (Fixture.command("b", ["dependsOn": ["missing"]]), ".dependsOn"),
      (Fixture.harness("b", ["continueFrom": "h"]), ".continueFrom"),
      (Fixture.harness("b", ["dependsOn": ["a"], "continueFrom": "a"]), ".continueFrom"),
    ])
  }

  func testStepsThatWaitForEachOtherAreRejected() throws {
    let steps = [
      Fixture.command("a", ["dependsOn": ["c"]]), Fixture.command("b", ["dependsOn": ["a"]]),
      Fixture.command("c", ["dependsOn": ["b"]]), Fixture.command("d", ["dependsOn": ["c"]]),
    ]
    XCTAssertEqual(try Fixture.places(Fixture.job(steps: steps)), ["steps[0].dependsOn"])
    XCTAssertEqual(
      try Fixture.places(Fixture.job(steps: [Fixture.command("a", ["dependsOn": ["a"]])])),
      ["steps[0].dependsOn"])
  }

  func testValuesThatNeverExistAreRejected() throws {
    try assertConditionsRejected([
      "steps.h.exitCode == 0", "steps.s.output == ''", "steps.s.json.ok == true",
      "params.missing == 'v'", "params.text.name == 'v'",
    ])
    // 起動する前なので、きっかけの条件式には `trigger` の値しか無い。監視コマンドには、それも無い。
    func places(_ kind: String, _ fields: Fields) throws -> [String] {
      try Fixture.places(Fixture.job(["triggers": [Fixture.trigger("t", kind, fields)]]))
    }
    XCTAssertEqual(
      try places("customEvent", ["event": "e", "when": "run.artifacts != null"]),
      ["triggers[0].when"])
    XCTAssertEqual(
      try places(
        "watchCommand",
        ["command": "ls", "args": ["{{trigger.id}}"], "intervalSeconds": 60, "on": "succeeded"]),
      ["triggers[0].args[0]"])
  }

  func testComparisonsThatAlwaysFailOrNeverMatchAreRejected() throws {
    try assertConditionsRejected([
      "steps.a.status == 'success'", "steps.a.status in ['failed', 'success']",
      "trigger.id == 'nigth'", "trigger.kind != 'timer'",
      "steps.a.exitCode == '0'", "params.count == 'v'", "params.config > 1",
      "params.count contains 1", "params.text", "params.text == 'v' && 1",
    ])
  }

  /// 先行ステップの状態が `on` で決まっているとき、それ以外の状態を調べるステップは始まることが無い。
  func testStatusesThatOnRulesOutAreRejected() throws {
    func issues(_ condition: String, _ fields: Fields = [:]) throws -> [JobDefinitionIssue] {
      let step = ["dependsOn": ["a"], "when": condition].merging(fields) { $1 }
      return try Fixture.issues(
        Fixture.job(steps: [Fixture.command("a"), Fixture.command("b", step)]))
    }
    let failed = "steps.a.status == 'failed'"
    let issue = try XCTUnwrap(issues(failed).first)
    XCTAssertEqual(issue.place, "steps[1].when")
    XCTAssertTrue(issue.reason.contains("\"on\": \"failed\""), issue.reason)
    XCTAssertFalse(try issues("steps.a.status in ['failed', 'skipped']").isEmpty)
    XCTAssertFalse(try issues("steps.a.status == 'skipped'", ["on": "any"]).isEmpty)

    XCTAssertEqual(try issues(failed, ["on": "failed"]), [])
    XCTAssertEqual(try issues(failed, ["join": "allSettled"]), [])
    XCTAssertEqual(try issues(failed, ["join": "any"]), [])
    XCTAssertEqual(try issues("steps.a.status in ['failed', 'succeeded']"), [])
    XCTAssertEqual(try issues("steps.a.status != 'failed'"), [])
    // `on` で決まるのは、直接の先行ステップの状態だけ。
    let between = Fixture.command("between", ["dependsOn": ["a"], "on": "failed"])
    let last = Fixture.command("b", ["dependsOn": ["between"], "when": failed])
    XCTAssertEqual(
      try Fixture.places(Fixture.job(steps: [Fixture.command("a"), between, last])), [])
  }

  func testMalformedConditionsAreRejected() throws {
    try assertConditionsRejected([
      "", "params.text = 'v'", "params.text == 'v", "params.text == 'v' and true", "(true",
      "text == 'v'", "steps.a == 'failed'", "steps.a.stdout == ''", "01 == 1",
    ])
  }

  /// リソースを確保したまま別のリソースを待つと、2 つの実行が互いを待って止まる。
  func testAStepRequestsOnlyResourcesItsJobHolds() throws {
    func places(job: [String], step: [String]) throws -> [String] {
      try Fixture.places(
        Fixture.job(["resources": job], steps: [Fixture.command("a", ["resources": step])]))
    }
    XCTAssertEqual(
      try places(job: ["simulator"], step: ["simulator", "gpu"]), ["steps[0].resources"])
    XCTAssertEqual(try places(job: ["simulator", "gpu"], step: ["gpu"]), [])
    XCTAssertEqual(try places(job: [], step: ["gpu"]), [])
  }

  private func assertConditionsRejected(
    _ conditions: [String], file: StaticString = #filePath, line: UInt = #line
  ) throws {
    try assertStepsRejected(
      conditions.map { condition in
        (Fixture.command("b", ["dependsOn": ["a", "h", "s"], "when": condition]), ".when")
      }, file: file, line: line)
  }
}
