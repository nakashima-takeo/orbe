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
      ["config", "set", "font-size", "14", "--workspace", "current", "--workspace", "nosuch"],
    ] {
      failure(
        control.orb(args), code: 2, message: "unknown option:",
        "解釈されなかった `\(args.joined(separator: " "))`")
    }

    let negative = control.orb(["config", "set", "font-size", "-1"])
    XCTAssertFalse(
      negative.stderr.contains("unknown option"),
      "`<value>` の席の `-1` を未知フラグとして弾いている: \(negative.stderr)")
  }

  func testConfigKeySlotRejectsFlagLikeTokensBeforeTouchingTheSocket() {
    for args in [
      ["config", "set", "-x", "5"], ["config", "set", "--workspce", "3"],
      ["config", "get", "-x"], ["config", "unset", "-x"],
    ] {
      failure(
        ControlProcess.orbWithoutServer(args), code: 2, message: "requires <key>",
        "`<key>` の席の `-` 始まり `\(args.joined(separator: " "))`")
    }
  }

  func testFlagLikeLeftoversAreRejectedBeforeTouchingTheSocket() {
    for args in [
      ["tab", "close", "--bogus"],
      ["tab", "close", "5", "--workspce", "3"],
      ["ws", "new", "proj", "--dir=/tmp/orbe-l4"],
    ] {
      failure(
        ControlProcess.orbWithoutServer(args, env: ["ORBE_TAB": "1"]), code: 2,
        message: "unknown option:",
        "解釈されなかったフラグを捨てた `\(args.joined(separator: " "))`")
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
    ] {
      failure(
        ControlProcess.orbWithoutServer(args, env: ["ORBE_TAB": "1"]), code: 2,
        message: "unexpected argument:",
        "席から溢れた `\(args.joined(separator: " "))`")
    }
  }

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
}
