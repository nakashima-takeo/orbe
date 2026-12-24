import Darwin
import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// コマンドの起動の内容と、終わり方ごとの結果。
extension JobRunnerTests {
  /// 1 つのジョブの、互いに独立したステップとして動かし、終わった実行を返す。
  private func runSteps(
    _ steps: [JobFields], _ fields: JobFields = [:], params: [String: JSONValue] = [:]
  ) throws -> JobRun {
    openRunner()
    try register("job", fields, steps: steps)
    return try ended(start("job", params))
  }

  // MARK: - 起動の内容

  /// 結果の受け取りと、残ったプロセスの見分けに使う環境変数は、定義の指定では変わらない。ほかは、定義の指定を優先する。
  func testTheCommandRunsWithTheFolderInputAndEnvironmentOfItsDefinition() throws {
    try FileManager.default.createDirectory(atPath: path("sub"), withIntermediateDirectories: true)
    try "#!/bin/sh\necho \"$(basename \"$PWD\") $1\"\n"
      .write(toFile: path("sub/tool"), atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755], ofItemAtPath: path("sub/tool"))

    let run = try runSteps([
      ["id": "tool", "kind": "command", "command": "./tool", "args": ["x"], "cwd": "sub"],
      Self.shell("input", "cat; echo end"),
      Self.shell(
        "env", #"echo '{"n":1}' > "$ORBE_JOB_OUTPUT"; echo "$PATH|$ORBE_JOB_ARTIFACTS""#,
        ["env": ["PATH": "/bin", "ORBE_JOB_OUTPUT": "/x", "ORBE_JOB_ARTIFACTS": "/x"]]),
    ])

    XCTAssertEqual(run.result("tool")?.output, "sub x")
    XCTAssertEqual(run.result("input")?.output, "end", "入力を待たずに進む")
    let artifacts = try runner.store.artifacts(of: run.id).path
    XCTAssertEqual(run.result("env")?.output, "/bin|\(artifacts)")
    XCTAssertEqual(run.result("env")?.json, try JSONValue(json: Data(#"{"n":1}"#.utf8)))
  }

  /// root の権限で動くプログラムは、残ったときに自分のものだと証明できないが、動かすのは拒否しない。
  func testASetuidProgramRuns() throws {
    let attributes = try FileManager.default.attributesOfItem(atPath: "/bin/ps")
    let permissions = try XCTUnwrap(attributes[.posixPermissions] as? Int)
    XCTAssertNotEqual(permissions & Int(S_ISUID), 0, "前提: `ps` は setuid のプログラム")

    // 引数が無いと、端末を持つプロセスの無い環境で、終了コード 1 になる。
    let run = try runSteps([
      ["id": "a", "kind": "command", "command": "/bin/ps", "args": ["-p", "1"]]
    ])

    XCTAssertEqual(run.statuses, ["a": .succeeded])
  }

  /// 定義に `env` を書かなくても、ログインシェルの PATH にあるプログラムと、同梱の `orb` を使える。Orbe の環境変数も渡る。
  func testWithoutItsOwnEnvironmentACommandFindsTheProgramsOfTheLoginShell() throws {
    let login = path("login")
    let bundled = try XCTUnwrap(BundledResources.root).appendingPathComponent("bin").path
    for (folder, name) in [(login, "tool"), (bundled, "orb")] {
      try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
      try FileManager.default.createSymbolicLink(
        atPath: "\(folder)/\(name)", withDestinationPath: "/bin/echo")
    }
    ShellPATH.shared = ShellPATH(probe: { "\(login):/usr/bin:/bin" })
    TestEnvironment.set(["INHERITED": "yes"])

    let run = try runSteps([
      ["id": "named", "kind": "command", "command": "tool", "args": ["x"]],
      ["id": "absolute", "kind": "command", "command": "\(login)/tool", "args": ["x"]],
      Self.shell("shell", #"echo "$(tool login) $(orb bundled) $INHERITED""#),
    ])

    XCTAssertEqual(run.result("named")?.output, "x")
    XCTAssertEqual(run.result("absolute")?.output, "x")
    XCTAssertEqual(run.result("shell")?.output, "login bundled yes")
  }

  /// `shell` は、パイプの途中の失敗も失敗とみなす。`;` で並べたコマンドは、前が失敗しても進む。
  func testAFailureInsideAPipeFailsOnlyShellSteps() throws {
    let run = try runSteps([
      Self.shell("piped", "false | true"),
      Self.shell("listed", "false; true"),
      Self.shell("allowed", "set +o pipefail; false | true"),
      ["id": "direct", "kind": "command", "command": "bash", "args": ["-c", "false | true"]],
    ])

    XCTAssertEqual(
      run.statuses,
      ["piped": .failed, "listed": .succeeded, "allowed": .succeeded, "direct": .succeeded])
  }

  // MARK: - 失敗

  private struct Failure {
    let step: JobFields
    let attempts: Int
    var exitCode: Int?
  }

  /// どの失敗にも理由が残る。もう一度試すのは、コマンドが失敗で終わったときだけ。起動できない失敗は、繰り返しても同じ結果になり、
  /// 終了コード 0 の後の、結果の JSON の誤りでは、コマンドの作業は済んでいる。
  func testOnlyCommandsThatEndedInFailureAreRetried() throws {
    let unset: JobFields = ["dependsOn": ["ok"], "env": ["V": "{{steps.ok.json.n}}"]]
    let failures = [
      Failure(step: Self.shell("code", "exit 3"), attempts: 2, exitCode: 3),
      Failure(step: Self.shell("signal", "kill -KILL $$"), attempts: 2),
      Failure(
        step: Self.shell("json", #"echo '{' > "$ORBE_JOB_OUTPUT""#), attempts: 1, exitCode: 0),
      Failure(
        step: ["id": "program", "kind": "command", "command": "no-such-program"], attempts: 1),
      Failure(step: Self.shell("folder", "true", ["cwd": "no-such-folder"]), attempts: 1),
      Failure(step: Self.shell("value", "true", unset), attempts: 1),
      Failure(
        step: ["id": "size", "kind": "command", "command": "true", "args": ["{{params.big}}"]],
        attempts: 1),
    ]
    let run = try runSteps(
      [Self.shell("ok", "true")]
        + failures.map { $0.step.merging(["retry": ["count": 1]]) { $1 } },
      ["params": ["big": JobFields()]],
      params: ["big": .string(String(repeating: "x", count: 1 << 20))])

    for failure in failures {
      let id = try XCTUnwrap(failure.step["id"] as? String)
      XCTAssertEqual(run.statuses[id], .failed, id)
      XCTAssertEqual(run.result(id)?.exitCode, failure.exitCode, id)
      let log = try attempts(run.id, id)
      XCTAssertEqual(log.count, failure.attempts, id)
      for attempt in log { XCTAssertNotNil(attempt.end?.reason, id) }
    }
  }

  /// 後続へ進むのは、最後の試行が終わってから。
  func testARetryThatSucceedsLetsLaterStepsGoOn() throws {
    let once = path("once")
    let run = try runSteps([
      Self.shell(
        "a", "[ -e '\(once)' ] && echo second && exit; touch '\(once)'; echo first; exit 1",
        ["retry": ["count": 3]]),
      Self.shell(
        "b", "echo \"$A\"", ["dependsOn": ["a"], "env": ["A": "{{steps.a.output}}"]]),
    ])

    XCTAssertEqual(run.status, .succeeded)
    XCTAssertEqual(run.result("b")?.output, "second")
    XCTAssertEqual(try attempts(run.id).map(\.end?.succeeded), [false, true])
  }

  /// `git log | head -5` のような書き方は、出力が多いと失敗する。理由が、許す書き方を示す。
  func testAReaderThatStopsEarlyFailsWithTheWayToAllowIt() throws {
    let run = try runSteps([
      Self.shell("plain", "yes | head -1"),
      Self.shell("allowed", "set +o pipefail; yes | head -1"),
    ])

    XCTAssertEqual(run.statuses, ["plain": .failed, "allowed": .succeeded])
    let reason = try XCTUnwrap(run.steps["plain"]?.reason)
    XCTAssertTrue(reason.contains("set +o pipefail;"), reason)
  }

  // MARK: - JSON の結果

  /// 途中から始まる出力は、書いたものと違う値として読めることがあるので、JSON とみなさない。
  func testOnlyWholeReadableJSONBecomesTheResult() throws {
    let run = try runSteps([
      Self.shell("output", #"echo '{"n":1}'"#),
      Self.shell("file", #"echo 1; echo 2 > "$ORBE_JOB_OUTPUT""#),
      Self.shell("text", "echo done"),
      Self.shell("cut", "printf x; head -c 300000 /dev/zero | tr '\\0' ' '; echo 1"),
      Self.shell("broken", #"echo kept; echo '{' > "$ORBE_JOB_OUTPUT""#),
      Self.shell(
        "large", #"(printf 1; head -c 300000 /dev/zero | tr '\0' ' ') > "$ORBE_JOB_OUTPUT""#),
      Self.shell("pipe", #"mkfifo "$ORBE_JOB_OUTPUT""#),
    ])

    XCTAssertEqual(run.result("output")?.json, try JSONValue(json: Data(#"{"n":1}"#.utf8)))
    XCTAssertEqual(run.result("file")?.json, .number(2), "ファイルが、標準出力より優先する")
    XCTAssertEqual(run.result("cut")?.output?.last, "1", "上限を超えた出力は、末尾が残る")
    for step in ["text", "cut"] {
      XCTAssertEqual(run.statuses[step], .succeeded, step)
      XCTAssertNil(run.result(step)?.json, step)
    }
    for step in ["broken", "large", "pipe"] {
      XCTAssertEqual(run.statuses[step], .failed, "\(step): 終了コードが 0 でも、結果を読めなければ失敗")
      XCTAssertNotNil(run.steps[step]?.reason, step)
    }
    XCTAssertEqual(run.result("broken")?.output, "kept")
  }

  // MARK: - 呼べない subjob

  /// 自分を呼ぶジョブは、登録の検査を通っていなくても、入れ子の上限で止まる。
  func testASubjobThatCannotBeCalledFailsItsStep() throws {
    openRunner()
    try register("strict", ["params": ["n": ["type": "number"]]], steps: [Self.shell("a", "true")])
    try registerUnchecked(
      "caller",
      steps: [
        Self.subjob("unknown", "no-such-job"),
        Self.subjob("value", "strict", ["params": ["n": "text"]]),
      ])
    try registerUnchecked("endless", steps: [Self.subjob("again", "endless")])

    let caller = try ended(start("caller"))
    XCTAssertEqual(caller.statuses, ["unknown": .failed, "value": .failed])
    for step in caller.steps.values { XCTAssertNotNil(step.reason) }

    var runs = [try ended(start("endless"))]
    while let next = runs[runs.count - 1].steps["again"]?.calledRun, runs.count < 20 {
      runs.append(try stored(next))
    }
    XCTAssertEqual(runs.count, 1 + JobGraph.longestNest)
    XCTAssertEqual(Set(runs.map(\.status)), [.failed])
  }
}
