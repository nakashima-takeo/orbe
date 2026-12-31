import XCTest

extension OrbeCliProcessTests {
  private static let helpFlags = ["--help", "-h"]

  private static let groups: [(path: [String], commands: [String])] = [
    (["config"], ["list", "get", "set", "unset"]),
    (["ws"], ["list", "new", "rename", "dir", "switch", "rm"]),
    (["tab"], ["list", "new", "close", "focus", "text", "send", "key"]),
    (["agent"], ["list", "spawn", "resume", "prompt"]),
    (["session"], ["log", "closed", "restore"]),
    (["harness"], ["status"]),
    (
      ["harness", "plugin"],
      ["list", "enable", "disable", "unset", "register", "update", "auto-update", "unregister"]
    ),
    (["harness", "agent"], ["list"]),
    (["harness", "priority"], ["list", "set", "note", "unset"]),
    (["harness", "trust"], ["list", "revoke"]),
    (["calendar"], ["list", "get", "set", "delete"]),
    (
      ["job"],
      [
        "list", "get", "set", "dry-run", "enable", "disable", "delete", "export", "import",
        "run", "emit", "plans", "hold", "release", "skip", "reschedule", "run-now",
        "force-succeed", "rerun", "cancel", "cancel-waiting", "runs", "show", "wait", "log",
        "open-conversation",
      ]
    ),
    (["job", "resource"], ["list", "set", "delete"]),
  ]

  private func usage(_ args: [String], status: Int32 = 0) -> String {
    let outcome = ControlProcess.orbWithoutServer(args)
    let label = (["orb"] + args).joined(separator: " ")
    XCTAssertEqual(outcome.status, status, "\(label) \(outcome.stderr)")
    XCTAssertEqual(outcome.stderr, "", label)
    XCTAssertFalse(outcome.stdout.isEmpty, label)
    return outcome.stdout
  }

  func testCommandGroupsDistinguishMissingCommandsFromHelpAndUnknownCommands() {
    let paths: [[String]] = [[]] + Self.groups.map(\.path)
    for path in paths {
      let expected = usage(path, status: 2)
      let domain = path.first.map { "orb \($0)" } ?? "orb"
      XCTAssertTrue(expected.hasPrefix("\(domain) — "), "\(path) \(expected)")
      if path.count > 1 {
        XCTAssertEqual(expected, usage([path[0], "--help"]), "\(path)")
      }
      let error = (["error: unknown"] + path + ["command: bogus\n"]).joined(separator: " ")
      XCTAssertEqual(usageError(path + ["bogus"]), error, "\(path)")
      for flag in Self.helpFlags {
        XCTAssertEqual(usage(path + [flag]), expected, "\(path) \(flag)")
        XCTAssertEqual(usage(path + [flag, "bogus"]), expected, "\(path) \(flag) bogus")
        let args = path + ["bogus", flag]
        XCTAssertEqual(usageError(args), error, "\(args)")
      }
    }
  }

  func testTopLevelJsonFlagPreservesUsageAndHelp() {
    let top = usage([], status: 2)
    XCTAssertEqual(usage(["--json"], status: 2), top)
    for flag in Self.helpFlags {
      XCTAssertEqual(usage(["--json", flag]), top)
    }
  }

  func testKnownCommandsShowTheirUsageWithoutTheServer() {
    let configSet = usage(["config", "set", "--help"])
    XCTAssertTrue(configSet.hasPrefix("orb config set <key> <value> "), configSet)
    for (path, commands) in Self.groups {
      let domain = usage([path[0], "--help"])
      for command in commands {
        let args = path + [command]
        let expected = args == ["config", "set"] ? configSet : domain
        for flag in Self.helpFlags {
          XCTAssertEqual(usage(args + [flag]), expected, "\(args) \(flag)")
        }
      }
    }

    let wait = usage(["wait", "--help"])
    XCTAssertTrue(wait.hasPrefix("orb wait — "), wait)
    XCTAssertEqual(usage(["wait", "-h"]), wait)
    for flag in Self.helpFlags {
      XCTAssertEqual(usage(["wait", "5", flag]), wait)
    }
  }

  func testHelpPrecedesWorkspaceLookupAndRequiredArgumentChecks() {
    for (path, cases) in [
      (
        ["config"],
        [
          ["list", "--workspace"], ["list", "--workspace", "bogus"],
          ["get", "--workspace", "font-size"], ["get", "--workspace", "font-size", "--bogus"],
          ["list", "--workspace", "current"], ["get", "--workspace", "current"],
          ["unset", "--workspace", "current"],
        ]
      ),
      (["config", "set"], [["font-size"], ["font-size", "14", "--workspace", "current"]]),
      (["tab"], [["list", "--workspace", "current"], ["new", "--workspace", "current"]]),
      (
        ["agent"],
        [
          ["list", "--workspace", "current"], ["spawn", "--workspace", "current"],
          ["resume", "codex", "--workspace", "current"],
          ["spawn", "--text", "x", "--stdin"], ["prompt", "--text", "x", "--stdin"],
        ]
      ),
      (
        ["harness"],
        [
          ["agent", "list", "--workspace", "current"],
          ["plugin", "enable", "--workspace", "current"],
          ["plugin", "register", "--plugin", "example", "--auto-update"],
        ]
      ),
      (["job"], [["get", "--workspace", "current"], ["set", "--workspace", "current"]]),
    ] {
      let expected = usage(path + ["--help"])
      for args in cases {
        for flag in Self.helpFlags {
          let command = path + args + [flag]
          XCTAssertEqual(usage(command), expected, "\(command)")
        }
      }
    }
  }

  func testHelpInAValueSlotIsNotTreatedAsHelp() {
    for (option, commands) in Self.valueOptions {
      for command in commands {
        let path = command.split(separator: " ").map(String.init)
        for flag in Self.helpFlags {
          let args = path + [option, flag]
          let error = usageError(args)
          XCTAssertTrue(error.hasPrefix("error: \(option) requires "), "\(args) \(error)")
        }
      }
    }
  }

  func testDuplicateSingleValueOptionsPrecedeHelp() {
    for (path, option, value) in [
      (["tab", "list"], "--workspace", "current"),
      (["tab", "send", "5"], "--text", "x"),
      (["ws", "new", "proj"], "--dir", "/tmp"),
      (["wait"], "--timeout-ms", "100"),
      (["job", "reschedule"], "--to", "2026-12-23T09:00:00+09:00"),
      (["job", "log"], "--step", "build"),
      (["harness", "trust", "revoke"], "--kind", "git"),
    ] {
      let args = path + [option, value, option]
      for flag in Self.helpFlags {
        for command in [args + [flag], args + [value, flag]] {
          XCTAssertEqual(usageError(command), "error: unknown option: \(option)\n", "\(command)")
        }
      }
    }
  }

  private static let valueOptions: [(String, [String])] = [
    (
      "--workspace",
      [
        "tab list", "tab new", "agent list", "agent spawn", "agent resume", "harness status",
        "harness plugin list", "harness plugin enable", "harness plugin disable",
        "harness plugin unset", "harness agent list", "job list", "job get", "job set",
        "job dry-run", "job enable", "job disable", "job delete", "job export", "job import",
        "job run", "job emit", "job plans", "job hold", "job release", "job skip",
        "job reschedule", "job run-now", "job cancel-waiting", "job runs",
      ]
    ),
    (
      "--dir",
      [
        "ws new proj", "tab new", "agent spawn", "agent resume", "harness status",
        "harness plugin list", "harness agent list",
      ]
    ),
    ("--plugin", ["harness plugin register", "harness plugin register --plugin example"]),
    ("--cmd", ["tab new"]),
    ("--text", ["tab send 5", "agent spawn", "agent prompt", "harness priority note"]),
    ("--key", ["tab key"]),
    ("--timeout-ms", ["agent spawn", "agent resume", "agent prompt", "wait", "job wait"]),
    ("--since", ["session log", "session closed"]),
    ("--until", ["session log"]),
    ("--limit", ["session log", "job runs"]),
    ("--session", ["session log"]),
    ("--kind", ["wait", "wait --kind title", "harness trust revoke"]),
    ("--value", ["wait"]),
    ("--after", ["wait"]),
    (
      "--file",
      ["harness priority set", "calendar set", "job set", "job dry-run", "job import", "job emit"]
    ),
    ("--version", ["calendar set", "job set", "job resource set"]),
    ("--days", ["job dry-run", "job plans"]),
    ("--capacity", ["job resource set"]),
    ("--param", ["job run", "job run --param n=1"]),
    ("--payload", ["job emit"]),
    ("--trigger", ["job hold", "job release", "job skip", "job reschedule", "job run-now"]),
    (
      "--at",
      ["session restore", "job hold", "job release", "job skip", "job reschedule", "job run-now"]
    ),
    ("--to", ["job reschedule"]),
    (
      "--step",
      [
        "job hold", "job release", "job skip", "job force-succeed", "job rerun",
        "job rerun --step build", "job log", "job open-conversation",
      ]
    ),
    ("--before", ["job runs"]),
    ("--attempt", ["job log"]),
    ("--tail-bytes", ["job log"]),
  ]

  func testMalformedWorkspaceAndTimeoutValuesTakePrecedenceOverHelp() {
    for (args, error) in [
      (["tab", "list", "--workspace", "bogus"], "invalid workspace id: bogus"),
      (["agent", "spawn", "--workspace", "bogus"], "invalid workspace id: bogus"),
      (["job", "list", "--workspace", "bogus"], "invalid workspace id: bogus"),
      (
        ["agent", "resume", "--timeout-ms", "abc"],
        "--timeout-ms requires a positive <milliseconds>"
      ),
    ] {
      for flag in Self.helpFlags {
        let command = args + [flag]
        XCTAssertEqual(usageError(command), "error: \(error)\n", "\(command)")
      }
    }
  }
}
