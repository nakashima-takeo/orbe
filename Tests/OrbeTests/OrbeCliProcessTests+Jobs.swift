import Foundation
import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

extension OrbeCliProcessTests {
  private func startJobs(
    on control: ControlProcess, now: @escaping () -> Date = { Date() }
  ) -> JobRunner {
    MainActor.assumeIsolated {
      let target = control.target
      let runner = JobRunner(
        now: now, localTimeZone: { .gmt },
        extensionCatalog: { target.session.harnessRuntimeCatalog(workspaceId: $0) },
        workspaceFolder: { id in target.workspaces.first { $0.id == id }?.rootPath },
        windowUsage: { target.windowUsage() },
        harness: JobConversations(target.harnessRuntime))
      ControlServer.shared.jobs = runner
      var isReady = false
      runner.whenReady { isReady = true }
      pumpMain(until: { isReady }, "ジョブ基盤が使えるようにならない")
      addTeardownBlock { MainActor.assumeIsolated { runner.close() } }
      return runner
    }
  }

  private func file(_ name: String, _ json: String) throws -> String {
    let url = TestScratch.caseDir.appendingPathComponent(name)
    try json.write(to: url, atomically: true, encoding: .utf8)
    return url.path
  }

  @discardableResult
  private func output(
    _ control: ControlProcess, _ args: [String], env: [String: String] = [:],
    stdin: String? = nil, file: StaticString = #filePath, line: UInt = #line
  ) -> String {
    let outcome = control.orb(args, env: env, stdin: stdin, file: file, line: line)
    XCTAssertEqual(
      outcome.status, 0, "\(args.joined(separator: " ")): \(outcome.stderr)", file: file, line: line
    )
    return outcome.stdout
  }

  @discardableResult
  private func set(
    _ control: ControlProcess, _ args: [String], stdin: String? = nil,
    file: StaticString = #filePath, line: UInt = #line
  ) throws -> String {
    let text = output(control, args, stdin: stdin, file: file, line: line)
    let cells = text.trimmingCharacters(in: .newlines).split(separator: "\t")
    XCTAssertEqual(cells.count, 2, text, file: file, line: line)
    return String(try XCTUnwrap(cells.last, file: file, line: line))
  }

  private static func job(
    _ id: String, _ step: String = #"{"id":"a","kind":"command","shell":"true"}"#
  )
    -> String
  {
    #"{"id":"\#(id)","steps":[\#(step)]}"#
  }

  func testAJobIsUnchangedByEditingAndByMovingToAnotherWorkspace() throws {
    let control = try startControlProcess()
    _ = startJobs(on: control)
    let here = try workspaceId(control, active: true)
    let there = try workspaceId(control, active: false)
    let text = #"""
      {"id": "nightly", "name": "夜間", "resources": ["db"],
        "params": {"rate": {"type": "number", "default": 9136.7}, "ratio": {"type": "number", "default": 0.1}},
        "triggers": [{"id": "night", "kind": "schedule", "calendar": "jp",
          "rule": {"kind": "weekly", "weekdays": ["mon"], "at": ["22:00"]}}],
        "steps": [{"id": "a", "kind": "command", "shell": "true"}]}
      """#
    let definition = try file("nightly.json", text)
    let calendar = try file("jp.json", #"{"id": "jp", "timeZone": "Asia/Tokyo"}"#)

    let calendarVersion = try set(control, ["calendar", "set", "--file", calendar])
    let resourceVersion = try set(control, ["job", "resource", "set", "db", "--capacity", "2"])
    let register = ["job", "set", "--file", definition, "--workspace"]
    let first = try set(control, register + [here])
    failure(control.orb(register + [here]), code: 1, message: "error -32009", "版の無い書き換え")

    let read = control.orb(["job", "get", "nightly", "--workspace", here])
    XCTAssertTrue(read.stderr.contains("version \(first)"), "書き戻すときに渡す版: \(read.stderr)")
    let second = try set(
      control, ["job", "set", "--stdin", "--version", first, "--workspace", here],
      stdin: read.stdout)

    let bundle = output(control, ["job", "export", "--workspace", here])
    let load = ["job", "import", "--stdin", "--workspace", there]
    let rows = output(control, load, stdin: bundle).split(separator: "\n").map {
      $0.split(separator: "\t").map(String.init)
    }
    XCTAssertEqual(rows.count, 3)
    XCTAssertEqual(rows.first, ["calendar", "jp", calendarVersion, "unchanged"])
    XCTAssertEqual(rows.dropFirst().first, ["resource", "db", resourceVersion, "unchanged"])
    let third = try XCTUnwrap(rows.last?[2])
    XCTAssertEqual(rows.last, ["job", "nightly", third, "added"])

    let moved = output(control, ["job", "get", "nightly", "--workspace", there])
    XCTAssertEqual(
      try JSONValue(json: Data(moved.utf8)), try JSONValue(json: Data(text.utf8)))
    XCTAssertEqual(
      Set(output(control, ["job", "list"]).split(separator: "\n")),
      [
        "\(here)\tnightly\t\(second)\tenabled\t-\t夜間",
        "\(there)\tnightly\t\(third)\tenabled\t-\t夜間",
      ])
  }

  func testADryRunShowsTheShiftedStartsAndLimitsAndFailsOnlyOnErrors() throws {
    let control = try startControlProcess()
    let now = MainActor.assumeIsolated { JobStoreTests.hours(0) }
    _ = startJobs(on: control) { now }
    let here = try workspaceId(control, active: true)
    let calendar = try file(
      "jp.json", #"{"id": "jp", "timeZone": "Asia/Tokyo", "closedDays": ["2027-01-18"]}"#)
    output(control, ["calendar", "set", "--file", calendar])
    func dryRun(_ step: String) throws -> ControlProcess.Outcome {
      let definition = try file(
        "job.json",
        #"""
        {"id": "job", "resources": ["db"],
          "triggers": [{"id": "night", "kind": "schedule", "calendar": "jp",
            "rule": {"kind": "weekly", "weekdays": ["mon"], "at": ["22:00"], "onClosedDay": "nextBusinessDay"}}],
          "steps": [{"id": "a", "kind": "command", "shell": "true"}, \#(step)]}
        """#)
      return control.orb([
        "job", "dry-run", "--file", definition, "--workspace", here, "--days", "7",
      ])
    }

    let warned = try dryRun(
      #"{"id": "h", "kind": "harness", "prompt": "p", "agent": "no-such-agent"}"#)
    XCTAssertEqual(warned.status, 0, warned.stderr)
    XCTAssertEqual(
      warned.stdout, "step\ta\t86400\nstep\th\t86400\nplan\tnight\t2027-01-19T22:00:00+09:00\n")
    for place in ["warning: resources: ", "warning: steps[1].agent: "] {
      XCTAssertTrue(warned.stderr.contains(place), "\(place): \(warned.stderr)")
    }

    let rejected = try dryRun(#"{"id": "s", "kind": "subjob", "job": "missing"}"#)
    failure(rejected, code: 1, message: "error: steps[1].job: ", "誤りのある定義")
    XCTAssertEqual(rejected.stdout, "")

    XCTAssertEqual(output(control, ["job", "list"]), "", "登録しない")
  }

  func testChangingADisabledJobTellsThatItStaysDisabled() throws {
    let control = try startControlProcess()
    _ = startJobs(on: control)
    let to = ["--stdin", "--workspace", try workspaceId(control, active: true)]
    let version = try set(control, ["job", "set"] + to, stdin: Self.job("disabled"))
    output(control, ["job", "disable", "disabled"] + to.dropFirst())

    for (args, job, isTold) in [
      (["dry-run"], "disabled", true), (["set", "--version", version], "disabled", true),
      (["dry-run"], "new", false), (["set"], "new", false),
    ] {
      let outcome = control.orb(["job"] + args + to, stdin: Self.job(job))
      XCTAssertEqual(outcome.status, 0, "\(args) \(job): \(outcome.stderr)")
      XCTAssertEqual(outcome.stderr.contains("disabled: "), isTold, "\(args) \(job)")
    }
  }

  private func tabId(_ control: ControlProcess, in workspace: String) throws -> String {
    let tabs = try XCTUnwrap(control.orbJSON(["tab", "list"])["tabs"] as? [[String: Any]])
    let tab = tabs.first { $0["workspaceId"] as? String == workspace }
    return "\(try XCTUnwrap(tab?["tabId"] as? Int))"
  }

  func testAJobIsLookedUpInTheWorkspaceItIsCalledFrom() throws {
    let control = try startControlProcess()
    _ = startJobs(on: control)
    let here = try workspaceId(control, active: true)
    let there = try workspaceId(control, active: false)
    for workspace in [here, there] {
      output(control, ["job", "set", "--stdin", "--workspace", workspace], stdin: Self.job("job"))
    }
    let inTab = ControlProcess.enclosingEnv(tab: try tabId(control, in: there), jobWorkspace: here)

    for (args, env, expected) in [
      (["--workspace", here], inTab, here), ([], inTab, there),
      ([], ControlProcess.enclosingEnv(jobWorkspace: there), there),
    ] {
      let text = output(control, ["job", "get", "job", "--json"] + args, env: env)
      let job = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
      XCTAssertEqual(job?["workspaceId"] as? String, expected, "\(args) \(env)")
    }
    failure(
      control.orb(["job", "delete", "job"]), code: 2, message: "no workspace in context", "宛先が無い")
  }

  func testRegistrationRefusesCurrentAndShowsTheCallingWorkspace() throws {
    let control = try startControlProcess()
    _ = startJobs(on: control)
    let here = try workspaceId(control, active: true)
    let there = try workspaceId(control, active: false)
    let definition = try file("job.json", Self.job("job"))

    for env in [
      ControlProcess.enclosingEnv(tab: try tabId(control, in: there), jobWorkspace: here),
      ControlProcess.enclosingEnv(jobWorkspace: there),
    ] {
      for action in ["set", "dry-run", "import"] {
        failure(
          control.orb(["job", action, "--file", definition, "--workspace", "current"], env: env),
          code: 2, message: there, "job \(action) \(env)")
      }
    }
    XCTAssertEqual(output(control, ["job", "list"]), "")
  }

  func testExplicitTargetsWorkWhenTabAndWorkspaceIdsCoincideAcrossInstances() throws {
    let control = try startControlProcess(workspaces: ["main"])
    _ = startJobs(on: control)
    let workspace = try workspaceId(control, active: true)
    let tab = try tabId(control, in: workspace)
    let env = [
      "ORBE_SOCK": ControlProcess.otherSocketPath, "ORBE_TAB": tab, "ORBE_JOB_WORKSPACE": workspace,
    ]
    let target = ["--workspace", workspace]
    output(control, ["job", "set", "--stdin"] + target, stdin: Self.job("job"))

    failure(
      control.orb(["tab", "close"], env: env), code: 2, message: "no tab in context", "tab close")
    output(control, ["tab", "text", tab], env: env)
    failure(
      control.orb(["job", "get", "job"], env: env), code: 2, message: "no workspace in context",
      "job get")
    let stored = output(control, ["job", "get", "job"] + target, env: env)
    XCTAssertEqual(
      try JSONValue(json: Data(stored.utf8)), try JSONValue(json: Data(Self.job("job").utf8)))
  }

  func testOrbInsideAJobOperatesOnTheWorkspaceOfThatJob() throws {
    let control = try startControlProcess()
    let runner = startJobs(on: control)
    let here = try workspaceId(control, active: true)
    let there = try workspaceId(control, active: false)
    let orb = ControlProcess.executable("orbe-cli").path
    let caller = Self.job(
      "caller",
      #"""
      {"id": "a", "kind": "command", "command": "\#(orb)", "args": ["job", "disable", "target"],
        "env": {"ORBE_TAB": ""}}
      """#)
    for workspace in [here, there] {
      for job in [Self.job("target"), caller] {
        output(control, ["job", "set", "--stdin", "--workspace", workspace], stdin: job)
      }
    }

    try MainActor.assumeIsolated {
      let key = JobKey(workspace: try XCTUnwrap(UUID(uuidString: there)), id: "caller")
      let run = try runner.start(key)
      pumpMain(
        until: { (try? runner.store.summary(of: run))?.endedAt != nil }, timeout: 20, "実行が終わらない")
      XCTAssertEqual(try runner.store.run(run)?.run.get().status, .succeeded)
      let disabled = try runner.jobs(in: .all).filter { !$0.isEnabled }.map(\.key)
      XCTAssertEqual(disabled, [JobKey(workspace: key.workspace, id: "target")])
    }
  }

  func testJobsThatCannotStartAreMarkedAndCanBeFixedOrDeleted() throws {
    let control = try startControlProcess()
    let runner = startJobs(on: control)
    let here = try workspaceId(control, active: true)
    let there = try workspaceId(control, active: false)
    let caller = Self.job("caller", #"{"id": "a", "kind": "subjob", "job": "orphan"}"#)
    let versions = try [
      (Self.job("broken"), here), (Self.job("orphan"), there), (caller, there),
    ].map { try set(control, ["job", "set", "--stdin", "--workspace", $1], stdin: $0) }
    try MainActor.assumeIsolated {
      try runner.store.perform {
        try $0.db.exec(
          "UPDATE jobs SET definition_json = '{\"id\":\"broken\"}' WHERE id = 'broken'")
      }
    }
    output(control, ["ws", "rm", there])

    XCTAssertEqual(
      Set(output(control, ["job", "list"]).split(separator: "\n")),
      [
        "\(here)\tbroken\t\(versions[0])\tenabled\tunreadable\t-",
        "\(there)\torphan\t\(versions[1])\tenabled\tmissing-workspace\t-",
        "\(there)\tcaller\t\(versions[2])\tenabled\tmissing-workspace\t-",
      ])

    let broken = control.orb(["job", "get", "broken", "--workspace", here])
    XCTAssertEqual(
      try JSONValue(json: Data(broken.stdout.utf8)), .object(["id": .string("broken")]))
    XCTAssertTrue(broken.stderr.contains("steps"), "読めない理由: \(broken.stderr)")
    let fixed = try set(
      control, ["job", "set", "--stdin", "--version", versions[0], "--workspace", here],
      stdin: Self.job("broken"))
    output(control, ["job", "delete", "orphan", "--workspace", there])
    failure(
      control.orb(["job", "set", "--stdin", "--workspace", there], stdin: Self.job("new")),
      code: 1, message: "error -32004", "無い workspace への登録")
    XCTAssertEqual(
      Set(output(control, ["job", "list"]).split(separator: "\n")),
      [
        "\(here)\tbroken\t\(fixed)\tenabled\t-\t-",
        "\(there)\tcaller\t\(versions[2])\tenabled\tmissing-workspace\t-",
      ])
  }

  func testARequestTooLargeForOrbeFailsWithTheReason() throws {
    let control = try startControlProcess()
    let script = String(repeating: "x", count: 9 << 20)
    let definition = try file(
      "large.json", Self.job("job", #"{"id":"a","kind":"command","shell":"\#(script)"}"#))

    failure(
      control.orb(["job", "set", "--file", definition, "--workspace", UUID().uuidString]), code: 1,
      message: "the request may be too large", "大きすぎる要求")
  }

  func testRegistrationNeedsAnExplicitWorkspaceAndSource() throws {
    let valid = try file("job.json", Self.job("job"))
    let malformed = try file("malformed.json", #"{"id": "#)
    let workspace = ["--workspace", UUID().uuidString]
    let inTab = ControlProcess.enclosingEnv(tab: "1", jobWorkspace: UUID().uuidString)
    for action in ["set", "dry-run", "import"] {
      for (args, message) in [
        (["--file", valid], "requires --workspace"), (workspace, "requires --file or --stdin"),
        (workspace + ["--file", malformed], "malformed.json"),
        (workspace + ["--file", valid, "--stdin"], "only one of"),
      ] {
        failure(
          ControlProcess.orbWithoutServer(["job", action] + args, env: inTab), code: 2,
          message: message, "job \(action) \(args)")
      }
    }
  }
}
