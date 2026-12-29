import XCTest

extension OrbeCliProcessTests {
  func testJobCommandsRequireAWorkspaceWhenTargetingAnotherInstance() {
    let env = [
      "ORBE_SOCK": ControlProcess.otherSocketPath, "ORBE_TAB": "1",
      "ORBE_JOB_WORKSPACE": UUID().uuidString,
    ]
    let plan = ["job", "--trigger", "hourly", "--at", "2027-01-15T09:00:00Z"]
    let commands: [[String]] = [
      ["get", "job"], ["enable", "job"], ["disable", "job"], ["delete", "job"], ["export"],
      ["run", "job"], ["emit", "pushed"], ["cancel-waiting", "job"], ["plans", "job"],
      ["runs", "job"], ["hold"] + plan, ["release"] + plan, ["skip"] + plan, ["run-now"] + plan,
      ["reschedule"] + plan + ["--to", "2027-01-15T10:00:00Z"],
    ]
    for args in commands {
      failure(
        ControlProcess.orbWithoutServer(["job"] + args, env: env), code: 2,
        message: "no workspace in context", "job \(args)")
    }
  }

  func testJobWorkspaceRequiresTheParentSocket() {
    for sock in [ControlProcess.otherSocketPath, nil, ""] as [String?] {
      var env = ["ORBE_JOB_WORKSPACE": UUID().uuidString]
      env["ORBE_SOCK"] = sock
      failure(
        ControlProcess.orbWithoutServer(["job", "get", "job"], env: env), code: 2,
        message: "no workspace in context", "job get \(env)")
    }
  }

  func testRegistrationOmitsTheParentWorkspaceHintForAnotherInstance() {
    let workspace = UUID().uuidString
    let env = [
      "ORBE_SOCK": ControlProcess.otherSocketPath, "ORBE_TAB": "1", "ORBE_JOB_WORKSPACE": workspace,
    ]
    for action in ["set", "dry-run", "import"] {
      let outcome = ControlProcess.orbWithoutServer(
        ["job", action, "--stdin", "--workspace", "current"], env: env)
      failure(outcome, code: 2, message: "see: orb ws list", "job \(action)")
      XCTAssertFalse(outcome.stderr.contains(workspace), outcome.stderr)
    }
  }

  func testAnAmbiguousTargetOfAJobOperationIsRejected() {
    let run = UUID().uuidString
    let at = ["--at", "2027-01-15T09:00:00Z"]
    for (args, message) in [
      (["skip", run, "--step", "a", "--trigger", "hourly"] + at, "not both"),
      (["skip", run, "--step", "a", "--workspace", UUID().uuidString], "--workspace"),
      (["skip", "job"] + at, "--trigger"),
      (["skip", "job"], "--step"),
      (["skip", "job", "--trigger", "hourly", "--at", "2027-01-15T09:00:00"], "offset"),
      (["run", "job", "--param", "n=1", "--param", "n=2"], "twice"),
      (["run", "job", "--param", "n"], "<name>=<value>"),
      (["log", run, "--attempt", "1"], "--step"),
    ] {
      failure(
        ControlProcess.orbWithoutServer(
          ["job"] + args, env: ControlProcess.enclosingEnv(jobWorkspace: UUID().uuidString)),
        code: 2, message: message, "job \(args)")
    }
  }
}
