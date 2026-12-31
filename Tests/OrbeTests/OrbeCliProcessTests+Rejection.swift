import Foundation
import XCTest

@testable import Orbe

extension OrbeCliProcessTests {
  func testUnconsumedFlagLikeTokensAreRejectedInsteadOfSilentlyDropped() throws {
    let control = try startControlProcess()

    for args in [
      ["tab", "new", "--workspace=3"],
      ["config", "unset", "font-size", "--workspace=3"],
      ["config", "set", "theme", "dark", "--workspace", "-1"],
    ] {
      failure(
        control.orb(args), code: 2, message: "unknown option:",
        "解釈されなかった `\(args.joined(separator: " "))`")
    }

    for args in [
      ["config", "set", "font-size", "-1"],
      ["config", "set", "font-size", "--workspace", "-1"],
    ] {
      failure(
        control.orb(args), code: 1, message: "error -32602: invalid key or value for font-size",
        args.joined(separator: " "))
    }
  }

  func testDuplicateConfigWorkspaceIsRejectedBeforeHelpAndPositionals() {
    for args in [
      ["config", "set", "font-size", "14", "--workspace", "current", "--workspace", "nosuch"],
      ["config", "set", "tab-title-font-family", "--workspace", "--workspace"],
      ["config", "list", "--workspace", "current", "--workspace", "--help"],
      ["config", "set", "font-size", "--workspace", "current", "--workspace", "--help"],
      ["config", "get", "--workspace", "font-size", "--workspace", "-h"],
    ] {
      XCTAssertEqual(usageError(args), "error: unknown option: --workspace\n", "\(args)")
    }
  }

  func testConfigKeySlotRejectsFlagLikeTokensBeforeTouchingTheSocket() {
    for (args, message) in [
      (["config", "set", "-x", "5"], "config set requires <key> <value>"),
      (["config", "set", "--workspce", "3"], "config set requires <key> <value>"),
      (["config", "get", "-x"], "config get requires <key>"),
      (["config", "unset", "-x"], "config unset requires <key>"),
    ] {
      XCTAssertEqual(usageError(args), "error: \(message)\n", "\(args)")
    }
  }

  func testFlagLikeLeftoversAreRejectedBeforeTouchingTheSocket() {
    for (args, option) in [
      (["tab", "close", "--bogus"], "--bogus"),
      (["tab", "close", "5", "--workspce", "3"], "--workspce"),
      (["ws", "list", "--"], "--"),
      (["ws", "new", "proj", "--dir=/tmp/orbe-l4"], "--dir=/tmp/orbe-l4"),
    ] {
      let error = usageError(args, env: ControlProcess.enclosingEnv(tab: "1"))
      XCTAssertEqual(error, "error: unknown option: \(option)\n", "\(args)")
    }
  }

  func testUnknownOptionsPrecedeRequiredArgumentsAndWorkspaceLookup() {
    for args in [
      ["tab", "send", "5"],
      ["tab", "key", "5"],
      ["agent", "prompt", "5"],
      ["agent", "spawn", "--text", "x", "--stdin"],
      ["tab", "list", "--workspace", "current"],
      ["tab", "new", "--workspace", "current"],
      ["agent", "list", "--workspace", "current"],
      ["agent", "spawn", "--workspace", "current"],
      ["agent", "resume", "--workspace", "current"],
      ["config", "list", "--workspace", "current"],
      ["config", "get", "--workspace", "font-size"],
      ["config", "get", "font-size", "--workspace", "current"],
      ["config", "set", "font-size", "14", "--workspace", "current"],
      ["config", "unset", "font-size", "--workspace", "current"],
    ] {
      let command = args + ["--bogus"]
      XCTAssertEqual(usageError(command), "error: unknown option: --bogus\n", "\(command)")
    }
  }

  func testExcessPositionalsAreRejectedInsteadOfSilentlyDropped() {
    for args in [
      ["config", "list", "3"],
      ["config", "get", "font-size", "extra"],
      ["config", "set", "font-size", "14", "extra"],
      ["config", "unset", "font-size", "extra"],
      ["ws", "list", "3"],
      ["ws", "new", "proj", "/tmp/orbe-l4"],
      ["ws", "rename", "3", "renamed", "extra"],
      ["ws", "dir", "3", "/tmp/orbe-l4", "extra"],
      ["ws", "switch", "3", "4"],
      ["ws", "rm", "3", "4"],
      ["tab", "list", "2"],
      ["tab", "close", "5", "6"],
      ["tab", "focus", "5", "6"],
      ["tab", "new", "/tmp/orbe-l4"],
      ["tab", "text", "5", "6"],
      ["tab", "send", "5", "6", "--text", "hi"],
      ["tab", "key", "5", "6", "--key", "enter"],
      ["agent", "list", "extra"],
      ["agent", "spawn", "claude", "extra"],
      ["agent", "resume", "claude", "sess-1", "extra"],
      ["agent", "prompt", "5", "6", "--text", "hi"],
      ["session", "log", "extra"],
      ["session", "closed", "extra"],
      ["wait", "5", "6"],
    ] + Self.excessJobPositionals {
      failure(
        ControlProcess.orbWithoutServer(args, env: ControlProcess.enclosingEnv(tab: "1")), code: 2,
        message: "unexpected argument:",
        "席から溢れた `\(args.joined(separator: " "))`")
    }
  }

  private static let excessJobPositionals = [
    ["job", "list", "extra"],
    ["job", "get", "nightly", "extra"],
    ["job", "set", "job.json", "--workspace", UUID().uuidString],
    ["job", "dry-run", "job.json", "--workspace", UUID().uuidString],
    ["job", "enable", "nightly", "extra"],
    ["job", "disable", "nightly", "extra"],
    ["job", "delete", "nightly", "extra"],
    ["job", "export", "bundle.json"],
    ["job", "import", "bundle.json", "--workspace", UUID().uuidString],
    ["job", "resource", "list", "extra"],
    ["job", "resource", "set", "db", "2"],
    ["job", "resource", "delete", "db", "extra"],
    ["calendar", "list", "extra"],
    ["calendar", "get", "jp", "extra"],
    ["calendar", "set", "jp.json"],
    ["calendar", "delete", "jp", "extra"],
    ["job", "run", "deploy", "extra"],
    ["job", "emit", "pushed", "{}"],
    ["job", "plans", "deploy", "extra"],
    ["job", "hold", "deploy", "extra", "--step", "a"],
    ["job", "release", "deploy", "extra", "--step", "a"],
    ["job", "skip", "deploy", "extra", "--step", "a"],
    ["job", "reschedule", "deploy", "extra"],
    ["job", "run-now", "deploy", "extra"],
    ["job", "force-succeed", "run-1", "extra"],
    ["job", "rerun", "run-1", "a"],
    ["job", "cancel", "run-1", "extra"],
    ["job", "cancel-waiting", "deploy", "extra"],
    ["job", "runs", "deploy", "extra"],
    ["job", "show", "run-1", "extra"],
    ["job", "wait", "run-1", "extra"],
    ["job", "log", "run-1", "a"],
    ["job", "open-conversation", "run-1", "a"],
  ]

  func testValueTakingFlagsRejectFlagLikeValues() {
    for (args, message) in [
      (["tab", "new", "--dir", "--cmd", "claude"], "--dir requires a <path> value"),
      (["tab", "new", "--dir"], "--dir requires a <path> value"),
      (["ws", "new", "proj", "--dir", ""], "--dir requires a <path> value"),
      (["ws", "dir", "current", "  "], "ws dir requires <id|current> <path>"),
      (["tab", "send", "5", "--text", "  "], "--text requires a value"),
    ] {
      failure(
        ControlProcess.orbWithoutServer(args), code: 2, message: message,
        "値の席が空いた `\(args.joined(separator: " "))`")
    }
  }

  func testEmitRejectsAnUnusableNameAndTwoPayloads() {
    for (args, message) in [
      (["my event"], "<event> must be 1-64 letters"),
      (["pushed", "--payload", "1", "--stdin"], "pass only one of --payload / --file / --stdin"),
    ] {
      failure(
        ControlProcess.orbWithoutServer(["job", "emit"] + args), code: 2, message: message,
        "`job emit \(args.joined(separator: " "))`")
    }
  }
}
