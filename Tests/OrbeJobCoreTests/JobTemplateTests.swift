import OrbeJobCore
import XCTest

/// `{{…}}` の埋め込み——値を文字列にする規則と、書いてよい場所。
///
/// 壊れると何が起きるか。値の中の記号をシェルが解釈し、意図しないコマンドが実行される。`git push` の宛先のような引数が
/// 空や別の値のまま、コマンドが実行される。書いた `{{…}}` が展開されずに、そのまま渡される。
final class JobTemplateTests: XCTestCase {
  private let values = JobValues(
    params: ["branch": .string("main"), "count": .number(3)],
    steps: [
      "a": .init(status: .succeeded, json: .object(["id": .number(1_234_567_890_123_456_789)]))
    ],
    triggerKind: .manual, artifacts: "/runs/1")

  private static let params: Fields = [
    "branch": ["default": "main"], "count": ["type": "number", "default": 1],
  ]

  private func action(_ step: Fields) throws -> JobStep.Action {
    let waiting = step.merging(["dependsOn": ["a"]]) { $1 }
    return try Fixture.define(
      Fixture.job(["params": Self.params], steps: [Fixture.command("a"), waiting])
    ).steps[1].action
  }

  func testValuesAreEmbeddedAsText() throws {
    let step = Fixture.program(
      "b", "git",
      [
        "HEAD:fix/{{params.branch}}", "{{ params.count }}/{{steps.a.json}}",
        "{{trigger.payload.tag ?? 'none'}}", "{{'{{.Names}}'}}",
      ], ["env": ["OUT": "{{run.artifacts}}/out"]])
    guard case .command(let command) = try action(step),
      case .executable("git", let args) = command.commandLine.program
    else { return XCTFail("git の起動として読めない") }
    XCTAssertEqual(
      try args.map { try $0.text(values) },
      ["HEAD:fix/main", "3/{\"id\":1234567890123456789}", "none", "{{.Names}}"])
    XCTAssertEqual(try command.commandLine.env["OUT"]?.text(values), "/runs/1/out")

    guard
      case .harness(let harness) = try action(
        Fixture.harness("b", ["prompt": "{{params.branch}} を直す"]))
    else { return XCTFail("ハーネスのステップとして読めない") }
    XCTAssertEqual(try harness.prompt.text(values), "main を直す")
  }

  func testAMissingValueIsNotEmbeddedAsEmptyText() throws {
    guard
      case .harness(let harness) = try action(
        Fixture.harness("b", ["prompt": "{{steps.a.output}}"]))
    else { return XCTFail("ハーネスのステップとして読めない") }
    XCTAssertThrowsError(try harness.prompt.text(values)) {
      XCTAssertTrue($0 is ExpressionValueError, "\($0)")
    }
  }

  /// 全体が 1 つの `{{…}}` なら、値の種類を保つ。
  func testSubjobParamsKeepTheKindOfTheValue() throws {
    let step = Fixture.subjob(
      "b", "other",
      [
        "params": [
          "count": "{{params.count}}", "label": "n={{params.count}}", "draft": false,
          "issue": ["raw": "{{steps.a.json}}", "tags": ["{{params.branch}}", 1]],
        ]
      ])
    guard case .subjob("other", let params) = try action(step) else {
      return XCTFail("サブジョブのステップとして読めない")
    }
    XCTAssertEqual(
      try params.mapValues { try $0.value(values) },
      [
        "count": .number(3), "label": .string("n=3"), "draft": .bool(false),
        "issue": .object([
          "raw": .object(["id": .number(1_234_567_890_123_456_789)]),
          "tags": .array([.string("main"), .number(1)]),
        ]),
      ])
  }

  /// 受け取った値を包んで渡し直す `subjob` では、値の入れ子が呼び出しのたびに深くなる。
  func testAValueThatGrewDeeperThan64LevelsIsNotPassedOn() throws {
    var deepest = JSONValue.array([])
    for _ in 1..<64 { deepest = .array([deepest]) }
    let job = try Fixture.define(
      Fixture.job(
        ["params": ["list": ["type": "array"]]],
        steps: [Fixture.subjob("a", "other", ["params": ["list": ["{{params.list}}"]]])]))
    guard case .subjob(_, let params) = job.steps[0].action else {
      return XCTFail("サブジョブのステップとして読めない")
    }
    XCTAssertEqual(try job.resolveParams(["list": deepest]), ["list": deepest])
    XCTAssertThrowsError(try job.resolveParams(["list": .array([deepest])]))
    XCTAssertThrowsError(
      try params["list"]?.value(JobValues(params: ["list": deepest], triggerKind: .manual)))
  }

  func testShellCommandLinesCannotEmbedValues() throws {
    let value = "{{params.text}}"
    let script = "echo \(value)"
    try assertStepsRejected([
      (Fixture.command("b", ["shell": script]), ".shell"),
      (Fixture.program("b", "bash", ["-c", script]), ".args[1]"),
      (Fixture.program("b", "/bin/zsh", ["-lc", script]), ".args[1]"),
      // macOS では、大文字で書いてもシェルが動く。
      (Fixture.program("b", "/bin/BASH", ["-c", script]), ".args[1]"),
      // 直前の文字と結合して 1 文字になる `{{` も、展開される。
      (Fixture.command("b", ["shell": "echo \u{600}\(value)"]), ".shell"),
      (Fixture.program("b", "bash", ["-c", "echo \u{600}\(value)"]), ".args[1]"),
      (Fixture.program("b", "sh", ["-e", "-c", script]), ".args[2]"),
      (Fixture.program("b", "bash", ["+x", "-c", script]), ".args[2]"),
      (Fixture.program("b", "bash", ["-o", "pipefail", "-c", script]), ".args[3]"),
      (Fixture.program("b", "bash", ["-oo", "errexit", "pipefail", "-c", script]), ".args[4]"),
      (Fixture.program("b", "zsh", ["--emulate", "sh", "-c", script]), ".args[3]"),
      (Fixture.program("b", "fish", ["--command", script]), ".args[1]"),
      (Fixture.program("b", "bash", ["-c", script, "_", value]), ".args[1]"),
      // スクリプトの直後の引数は、シェルによってはオプションとして読まれる。
      (Fixture.program("b", "fish", ["-c", "echo $argv", value]), ".args[2]"),
      (Fixture.program("b", "bash", [value]), ".args[0]"),
    ])
    // `-c` の位置は正しいので、原因のオプションを示さないと直せない。
    let strict = Fixture.program("b", "bash", ["-euo", "pipefail", "-c", "echo", "_", value])
    let issue = try XCTUnwrap(Fixture.issues(Fixture.jobEnding(with: strict)).first)
    XCTAssertEqual(issue.place, "steps[3].args[5]")
    XCTAssertTrue(issue.reason.contains("-euo"), issue.reason)
    // スクリプトのファイルの後、`-c` のスクリプトと名前の後、`env` の値には書ける。
    for step in [
      Fixture.program("b", "bash", ["-c", "echo \"$1\"", "_", value]),
      Fixture.program("b", "bash", ["-e", "deploy.sh", "-c", value]),
      Fixture.command("b", ["shell": "echo \"$TEXT\"", "env": ["TEXT": value]]),
    ] {
      XCTAssertEqual(try Fixture.places(Fixture.jobEnding(with: step)), [], "\(step)")
    }
  }

  func testFieldsThatAreNotExpandedRejectPlaceholders() throws {
    let value = "{{params.text}}"
    try assertStepsRejected([
      (Fixture.program("b", value, []), ".command"), (Fixture.command("b", ["cwd": value]), ".cwd"),
      (Fixture.command("b", ["env": [value: "x"]]), ".env[\"\(value)\"]"),
      (Fixture.harness("b", ["skill": value]), ".skill"),
      (Fixture.harness("b", ["role": value]), ".role"),
      (Fixture.harness("b", ["cli": "claude", "model": value]), ".model"),
      (Fixture.subjob("b", "other", ["params": [value: "x"]]), ".params[\"\(value)\"]"),
      // 埋め込めるのは値だけで、条件は書けない。
      (Fixture.harness("b", ["prompt": "{{params.count > 1}}"]), ".prompt"),
      (Fixture.harness("b", ["prompt": "{{params.text"]), ".prompt"),
    ])
    let job: Fields = [
      "name": value, "description": value, "location": ["kind": "worktree", "base": value],
      "params": ["list": ["type": "array", "default": [value]]],
      "triggers": [Fixture.trigger("t", "fileWatch", ["paths": [value], "exclude": [value]])],
    ]
    XCTAssertEqual(
      Set(try Fixture.places(Fixture.job(job))),
      [
        "name", "description", "location.base", "params.list.default", "triggers[0].paths[0]",
        "triggers[0].exclude[0]",
      ])
  }
}
