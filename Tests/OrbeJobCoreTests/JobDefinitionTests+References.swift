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
    func after(_ condition: String) -> Fields {
      Fixture.command("b", ["dependsOn": ["a"], "when": condition])
    }
    try assertStepsRejected([
      (Fixture.command("b", ["when": "steps.b.status == 'failed'"]), ".when"),
      (Fixture.command("b", ["when": "steps.missing.status == 'failed'"]), ".when"),
      // 式のどこに書いた参照も調べる。`a` だけを待っている。
      (after("steps.a.exitCode == 0 && steps.h.status == 'failed'"), ".when"),
      (after("!(steps.h.status == 'failed')"), ".when"),
      (after("'failed' == steps.h.status"), ".when"),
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
    for condition in ["run.artifacts != null", "trigger.id == 'nigth'"] {
      XCTAssertEqual(
        try places("customEvent", ["event": "e", "when": condition]), ["triggers[0].when"],
        condition)
    }
    XCTAssertEqual(
      try places(
        "watchCommand",
        ["command": "ls", "args": ["{{trigger.id}}"], "intervalSeconds": 60, "on": "succeeded"]),
      ["triggers[0].args[0]"])
  }

  func testComparisonsThatAlwaysFailOrNeverMatchAreRejected() throws {
    try assertConditionsRejected([
      "steps.a.status == 'success'", "steps.a.status in ['failed', 'success']",
      "!('success' in [steps.a.status])", "(steps.a.status ?? 'none') != 'success'",
      "(steps.a.status ?? null) != 'success'",
      "trigger.id == 'nigth'", "trigger.kind != 'timer'",
      "steps.a.exitCode == '0'", "params.count == 'v'", "params.config > 1",
      "params.count contains 1", "params.text", "params.text == 'v' && 1",
    ])
  }

  /// 決して真にならない `when` を書いたステップは、スキップされ続ける。成り立つことのある条件まで拒否すると、正しいジョブを登録できない。
  func testConditionsThatAreNeverTrueAreRejected() throws {
    func issues(_ condition: String, _ fields: Fields = [:]) throws -> [JobDefinitionIssue] {
      let step = ["dependsOn": ["a"], "when": condition].merging(fields) { $1 }
      return try Fixture.issues(
        Fixture.job(
          ["params": ["force": ["type": "boolean"]]],
          steps: [Fixture.command("a"), Fixture.command("c"), Fixture.command("b", step)]))
    }
    let failed = "steps.a.status == 'failed'"
    let never: [(String, Fields)] = [
      (failed, [:]), (failed, ["join": "any"]), ("steps.a.status == 'skipped'", ["on": "any"]),
      ("steps.a.status in ['failed', 'skipped']", [:]), ("steps.a.status != 'succeeded'", [:]),
      ("\(failed) && params.force", [:]), ("(steps.a.status ?? 'x') == 'failed'", [:]),
      ("false", [:]),
    ]
    for (condition, fields) in never {
      XCTAssertEqual(
        try issues(condition, fields).map(\.place), ["steps[2].when"], "\(condition) \(fields)")
    }
    let reason = try XCTUnwrap(issues(failed).first).reason
    XCTAssertTrue(reason.contains("\"on\": \"failed\""), reason)

    let possible: [(String, Fields)] = [
      (failed, ["on": "failed"]), (failed, ["join": "allSettled"]),
      (failed, ["join": "any", "dependsOn": ["a", "c"]]), ("\(failed) || params.force", [:]),
      ("(steps.a.status ?? 'none') == 'none'", ["join": "any", "dependsOn": ["a", "c"]]),
      ("\(failed) || steps.a.status == 'succeeded'", [:]), ("!(\(failed))", [:]),
      ("steps.a.status in ['failed', 'succeeded']", [:]), ("steps.a.status != 'failed'", [:]),
    ]
    for (condition, fields) in possible {
      XCTAssertEqual(try issues(condition, fields), [], "\(condition) \(fields)")
    }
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
