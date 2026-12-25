import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension OrbeCliAgentProcessTests {
  private func makeWrapperScript(marker: String) throws -> String {
    let dir = TestScratch.caseDir.appendingPathComponent("custom-bin", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let wrapper = dir.appendingPathComponent("wrap-codex.sh")
    let body = "#!/bin/sh\necho \"\(marker) ENV=$ORBE_WRAP_ENV ARGS=$*\"\nexec cat\n"
    try Data(body.utf8).write(to: wrapper)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapper.path)
    return wrapper.path
  }

  func testAgentListWorkspaceFlagRequiresValidId() throws {
    let control = try startControlProcess(workspaces: ["main"])

    let bare = control.orb(["agent", "list", "--workspace"])
    XCTAssertEqual(bare.status, 2, bare.stderr)
    XCTAssertTrue(bare.stderr.contains("--workspace requires an <id>"), bare.stderr)

    let invalid = control.orb(["agent", "list", "--workspace", "nosuch"])
    XCTAssertEqual(invalid.status, 2, invalid.stderr)
    XCTAssertTrue(invalid.stderr.contains("invalid workspace id: nosuch"), invalid.stderr)

    let missing = control.orb(["agent", "list", "--workspace", UUID().uuidString])
    XCTAssertEqual(missing.status, 1, missing.stderr)
    XCTAssertTrue(missing.stderr.contains("workspace not found"), missing.stderr)
  }

  func testCustomLaunchCommandAcrossOrbConfigListSpawnAndMcp() throws {
    let marker = "CUSTOM_CODEX_" + String(format: "%08x", UInt32.random(in: 0...UInt32.max))
    let wrapperPath = try makeWrapperScript(marker: marker)
    let control = try startControlProcess(workspaces: ["main", "background"])
    let wsList = try XCTUnwrap(control.orbJSON(["ws", "list"])["workspaces"] as? [[String: Any]])
    let bgId = try XCTUnwrap(wsList.first { $0["active"] as? Bool == false }?["id"] as? String)

    let bad = control.orb(["config", "set", "agent-command-codex", "if true; then codex"])
    XCTAssertEqual(bad.status, 1, "POSIX 構文違反は RPC エラー exit 1: \(bad.stderr)")
    XCTAssertTrue(bad.stderr.contains("-32602"), bad.stderr)

    let cmd = "ORBE_WRAP_ENV=from-bg '\(wrapperPath)' --custom"
    let setOk = control.orb([
      "config", "set", "agent-command-codex", "  \(cmd)  ", "--workspace", bgId,
    ])
    XCTAssertEqual(setOk.status, 0, setOk.stderr)
    XCTAssertEqual(setOk.stdout, "ok: agent-command-codex = \(cmd) [workspace]\n")

    let mainList = control.orb(["agent", "list"])
    XCTAssertEqual(mainList.status, 0, mainList.stderr)
    XCTAssertTrue(mainList.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

    let bgPlain = control.orb(["agent", "list", "--workspace", bgId])
    XCTAssertEqual(bgPlain.status, 0, bgPlain.stderr)
    XCTAssertEqual(bgPlain.stdout, "codex\t-\t\(cmd)\n")

    let mcpAgents = try XCTUnwrap(
      control.mcpJSON("list_agents", ["workspaceId": bgId])["agents"] as? [[String: Any]])
    XCTAssertEqual(mcpAgents.count, 1)
    XCTAssertEqual(mcpAgents[0]["command"] as? String, "codex")
    XCTAssertTrue(mcpAgents[0]["path"] is NSNull)
    XCTAssertEqual(mcpAgents[0]["launchCommand"] as? String, cmd)

    let spawned = control.orbJSON([
      "agent", "spawn", "codex", "--workspace", bgId, "--text", "hello-custom",
    ])
    let tab = try XCTUnwrap(spawned["tabId"] as? Int)
    let agent = try XCTUnwrap(spawned["agent"] as? [String: Any])
    XCTAssertTrue(agent["path"] is NSNull)
    XCTAssertEqual(agent["launchCommand"] as? String, cmd)
    let screen = waitForTabText(control, tab: tab, contains: marker)
    XCTAssertTrue(
      screen.contains("\(marker) ENV=from-bg ARGS=--custom -- hello-custom"),
      "カスタム起動コマンドの環境変数前置と追加引数が実タブへ届いている: \(screen)")

    let unset = control.orb(["config", "unset", "agent-command-codex", "--workspace", bgId])
    XCTAssertEqual(unset.status, 0, unset.stderr)
    XCTAssertEqual(
      (control.orbJSON(["agent", "list", "--workspace", bgId])["agents"] as? [[String: Any]])?
        .count, 0)
  }
}
