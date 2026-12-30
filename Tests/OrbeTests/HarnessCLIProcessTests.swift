import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

final class HarnessCLIProcessTests: OrbeTestCase {
  private func run(
    _ control: ControlProcess, _ args: [String], file: StaticString = #filePath, line: UInt = #line
  ) -> String {
    let outcome = control.orb(["harness"] + args)
    XCTAssertEqual(
      outcome.status, 0, "orb harness \(args) が exit 0 でない: \(outcome.stderr)", file: file,
      line: line)
    return outcome.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  func testHarnessSubcommandsReadAndWriteTheConfigDatabase() throws {
    let control = try startControlProcess()
    func run(_ args: [String], line: UInt = #line) -> String {
      self.run(control, args, line: line)
    }

    let status = control.orbJSON(["harness", "status"])
    XCTAssertNotNil(status["seq"], "--json は control の result を seq ごと出す")
    XCTAssertEqual(status["targetPath"] as? String, "/tmp")
    let workspace = try XCTUnwrap((status["workspace"] as? [String: Any])?["id"] as? String)

    XCTAssertEqual(
      run(["plugin", "disable", "kit", "--workspace", "current"]),
      "ok: kit disabled [workspace:\(workspace)]")
    XCTAssertEqual(
      run(["plugin", "list"]), "kit\torphaned\t-\tdisabled(ws)\t-\t-\t-\t-\t-\t-\t-\t-",
      "カタログに無いプラグインの設定を確認できる")
    XCTAssertEqual(
      run(["plugin", "enable", "kit", "--workspace", "current"]),
      "ok: kit enabled [workspace:\(workspace)]")
    XCTAssertEqual(
      run(["plugin", "list"]), "kit\torphaned\t-\tenabled(ws)\t-\t-\t-\t-\t-\t-\t-\t-")
    XCTAssertEqual(
      run(["plugin", "unset", "kit", "--workspace", workspace]),
      "unset: kit [workspace:\(workspace)] (effective: enabled)")
    XCTAssertEqual(run(["plugin", "list"]), "")

    XCTAssertEqual(
      run(["priority", "set", "claude:opus", "codex:gpt-5"]), "ok: claude:opus,codex:gpt-5")
    XCTAssertEqual(
      run(["priority", "note", "claude:opus", "--text", "設計・調査"]), "ok: claude:opus\t設計・調査")
    let beforeNote = run(["priority", "list"])
    XCTAssertEqual(beforeNote, "1\tclaude\topus\t設計・調査\n2\tcodex\tgpt-5\t-")
    let noteFromStdin = ["harness", "priority", "note", "codex:gpt-5", "--stdin"]
    XCTAssertEqual(
      control.orb(noteFromStdin, stdin: "- 実装\n").stdout, "ok: codex:gpt-5\t- 実装\n",
      "標準入力の末尾の改行はメモに含めない")
    let cleared = control.orb(noteFromStdin, stdin: "")
    XCTAssertEqual(cleared.status, 0, cleared.stderr)
    XCTAssertEqual(cleared.stdout, "cleared: codex:gpt-5\n")
    XCTAssertEqual(run(["priority", "list"]), beforeNote, "空の標準入力で対象のメモだけを削除する")
    XCTAssertEqual(run(["priority", "note", "claude:opus", "--clear"]), "cleared: claude:opus")
    let document = TestScratch.caseDir.appendingPathComponent("priority.json")
    try Data(#"[{"cli": "agy", "model": "gemini", "note": "大規模コード読解"}]"#.utf8).write(to: document)
    XCTAssertEqual(run(["priority", "set", "--file", document.path]), "ok: agy:gemini")
    XCTAssertEqual(run(["priority", "list"]), "1\tagy\tgemini\t大規模コード読解")
    XCTAssertEqual(run(["priority", "unset"]), "unset: priority")
    XCTAssertEqual(run(["priority", "list"]), "")

    XCTAssertEqual(run(["trust", "list"]), "")
    XCTAssertEqual(run(["trust", "revoke", "/gone/repo"]), "not trusted: /gone/repo")

    let missing = control.orb(["harness", "status", "--dir", "/tmp/orbe-no-such-dir"])
    XCTAssertEqual(missing.status, 1, "実在しない --dir は control が拒否する")
    XCTAssertTrue(
      missing.stderr.contains("-32602: invalid dir: not an existing directory"), missing.stderr)
    let invalidModel = control.orb(["harness", "priority", "set", "gemini:pro"])
    XCTAssertEqual(invalidModel.status, 1, "CLI 名の語彙は control が検証する")
    let invalidKind = control.orb([
      "harness", "trust", "revoke", "/gone/repo", "--kind", "worktree",
    ])
    XCTAssertEqual(invalidKind.status, 1, "--kind の語彙は control が検証する")
    XCTAssertTrue(invalidKind.stderr.contains("invalid kind"), invalidKind.stderr)
  }

  func testPluginsAreRegisteredUpdatedAndUnregisteredFromTheCommandLine() throws {
    let control = try startControlProcess()
    func orb(_ args: [String]) -> ControlProcess.Outcome {
      control.orb(["harness", "plugin"] + args)
    }
    let remote = try HarnessPluginRemoteFixture("acme/market")
    for name in ["sales", "legal"] { try remote.skill("draft", in: name) }
    try remote.marketplace(
      """
      {"name":"acme","plugins":[
        {"name":"sales","source":"./sales","description":"営業"},
        {"name":"legal","source":"./legal"},
        {"name":"gone","source":"./gone"}
      ]}
      """)
    let first = String(remote.publish().prefix(7))

    let selection = orb(["register", remote.url])
    XCTAssertEqual(selection.status, 2, selection.stderr)
    XCTAssertEqual(selection.stdout, "")
    XCTAssertEqual(
      selection.stderr.split(separator: "\n").dropFirst().map { $0.split(separator: "\t").first },
      ["  sales", "  legal", "  gone"])
    XCTAssertEqual(orb(["list"]).stdout, "", "選択が要るときは何も登録しない")

    let partial = orb(["register", remote.url, "--plugin", "sales", "--plugin", "gone"])
    XCTAssertEqual(partial.status, 1, partial.stderr)
    XCTAssertEqual(
      partial.stdout, "registered: sales\tgithub:acme/market@\(first) auto:off\n")
    XCTAssertTrue(partial.stderr.hasPrefix("failed: gone\t"), partial.stderr)

    let folder = TestScratch.caseDir.appendingPathComponent("local-kit", isDirectory: true)
    try ExtensionCatalogFixture.skill(in: folder, "review")
    XCTAssertEqual(
      orb(["register", folder.path]).stdout,
      "registered: local-kit\tlocal:\(folder.path)\n")

    try remote.skill("draft", body: "次の本文", in: "sales")
    let second = String(remote.publish().prefix(7))
    XCTAssertEqual(orb(["update", "sales"]).stdout, "updated: sales \(first) -> \(second)\n")
    XCTAssertEqual(orb(["update", "sales"]).stdout, "up to date: sales \(second)\n")
    XCTAssertEqual(orb(["auto-update", "sales", "on"]).stdout, "ok: sales auto-update on\n")
    XCTAssertEqual(
      orb(["list"]).stdout.split(separator: "\n").map { $0.components(separatedBy: "\t").last },
      ["local:\(folder.path)", "github:acme/market@\(second) auto:on"])

    let local = orb(["update", "local-kit"])
    XCTAssertEqual(local.status, 1)
    XCTAssertTrue(local.stderr.hasPrefix("error -32602: "), local.stderr)
    for plugin in ["sales", "local-kit"] {
      XCTAssertEqual(orb(["unregister", plugin]).stdout, "unregistered: \(plugin)\n")
    }
    XCTAssertEqual(orb(["list"]).stdout, "")
    let missing = orb(["unregister", "sales"])
    XCTAssertEqual(missing.status, 1)
    XCTAssertTrue(missing.stderr.hasPrefix("error -32004: "), missing.stderr)
    XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path), "元のフォルダは残る")
  }

  func testTrustRevokeReportsTheTrustStillInEffect() throws {
    let repo = try TempGitRepo(name: "coexist")
    let control = try startControlProcess()
    let gitScope = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: repo.root)?.scope)
    let root = String(gitScope.path.dropLast("/.git".count))
    let directoryScope = try XCTUnwrap(HarnessRepositoryScope.directory(root))
    try MainActor.assumeIsolated {
      let store = control.target.harnessConfigStore
      try store.setRepositoryTrust(scope: gitScope)
      try store.setRepositoryTrust(scope: directoryScope)
    }

    let outcome = control.orb(["harness", "trust", "revoke", root])
    XCTAssertEqual(outcome.status, 0, outcome.stderr)
    XCTAssertEqual(
      outcome.stdout,
      "revoked: directory \(root)\nstill trusted: git \(gitScope.path) "
        + "(revoke it with: orb harness trust revoke \(gitScope.path) --kind git)\n")
    XCTAssertEqual(
      control.orb(["harness", "trust", "revoke", gitScope.path, "--kind", "git"]).stdout,
      "revoked: git \(gitScope.path)\n", "残る信頼が無ければ案内しない")

    let workspace = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: "/tmp")?.scope)
    XCTAssertEqual(
      control.orb(["harness", "trust", "revoke", "/tmp"]).stdout,
      "still trusted: \(workspace.kind.rawValue) \(workspace.path) "
        + "(it is the location of a workspace)\n", "取り消せない信頼に取消を案内しない")
  }

  func testWorkspaceFlagTargetsTheNamedBackgroundWorkspace() throws {
    let control = try startControlProcess()
    let background = try XCTUnwrap(
      control.target.session.controlListWorkspaces().first {
        $0["name"] as? String == "background"
      }?["id"]
        as? String)

    XCTAssertEqual(
      run(control, ["plugin", "disable", "kit", "--workspace", background]),
      "ok: kit disabled [workspace:\(background)]")
    XCTAssertEqual(
      run(control, ["plugin", "list", "--workspace", background]),
      "kit\torphaned\t-\tdisabled(ws)\t-\t-\t-\t-\t-\t-\t-\t-", "指定した背景 WS の上書きを読む")
    XCTAssertEqual(run(control, ["plugin", "list"]), "", "背景 WS の上書きはアクティブ WS に混ざらない")
    XCTAssertEqual(
      run(control, ["plugin", "unset", "kit", "--workspace", background]),
      "unset: kit [workspace:\(background)] (effective: enabled)")
  }

  func testSyntaxErrorsExitTwoWithoutTheServer() {
    let refused: [[String]] = [
      ["status", "--workspace", "main"],
      ["agent", "list", "--dir", "repo"],
      ["role", "list"],
      ["plugin", "list", "--dir", "~/repo"],
      ["plugin", "enable"],
      ["plugin", "register"],
      ["plugin", "register", "./kit"],
      ["plugin", "register", "~/kit"],
      ["plugin", "register", "/kit", "--auto-update"],
      ["plugin", "auto-update", "kit", "yes"],
      ["priority", "set"],
      ["priority", "set", "claude:opus", "--workspace", "current"],
      ["priority", "set", "claude:"],
      ["priority", "set", ":opus"],
      ["priority", "set", "opus"],
      ["priority", "set", "claude:opus", "--stdin"],
      ["priority", "note", "--clear"],
      ["priority", "note", "claude:opus"],
      ["priority", "note", "claude:opus", "--text", "a", "--clear"],
      ["trust", "revoke", "repo"],
    ]
    for args in refused {
      let outcome = ControlProcess.orbWithoutServer(["harness"] + args)
      XCTAssertEqual(outcome.status, 2, "orb harness \(args): \(outcome.stderr)")
    }
    let help = ControlProcess.orbWithoutServer(["harness", "priority", "set", "--help"])
    XCTAssertEqual(help.status, 0, help.stderr)
    XCTAssertTrue(help.stdout.contains("orb harness trust revoke"), help.stdout)
  }

  func testHumanOutputKeepsRowsAndColumnsAgainstUntrustedText() throws {
    let repo = TestScratch.caseDir.appendingPathComponent("repo")
    try ExtensionCatalogFixture.agent(
      in: repo.appendingPathComponent(".orbe"), "writer", description: "a\nreview\torphaned\tforged"
    )
    let control = try startControlProcess()

    let outcome = control.orb(["harness", "agent", "list", "--dir", repo.path])
    XCTAssertEqual(outcome.status, 0, outcome.stderr)
    let lines = outcome.stdout.split(separator: "\n", omittingEmptySubsequences: false)
    XCTAssertEqual(lines.count, 2, "1 行と末尾の改行だけ: \(outcome.stdout.debugDescription)")
    let cells = lines[0].split(separator: "\t", omittingEmptySubsequences: false)
    XCTAssertEqual(cells.count, 6, outcome.stdout.debugDescription)
    XCTAssertEqual(cells[4], "agents/writer.md")
    XCTAssertEqual(cells.first, "writer")
    XCTAssertTrue(
      cells.last?.hasPrefix("a review orphaned forged") == true, String(cells.last ?? ""))
  }

  func testStatusCountsNamesAndNotesButIdentifiesEachCollidingFileAndDiagnostic() throws {
    let repo = TestScratch.caseDir.appendingPathComponent("repo")
    let kit = repo.appendingPathComponent(".orbe/plugins/kit")
    for folder in ["a", "b"] {
      try ExtensionCatalogFixture.agent(in: kit, "\(folder)/check")
      try ExtensionCatalogFixture.write(
        "---\ndescription: 説明\n---\n",
        to: kit.appendingPathComponent("skills/\(folder)/check/SKILL.md"))
    }
    try ExtensionCatalogFixture.write("x", to: kit.appendingPathComponent("commands/run.md"))
    try ExtensionCatalogFixture.mcp(
      in: kit, #"{"mcpServers": {"off": {"command": "node", "disabled": true}}}"#)
    let control = try startControlProcess()

    let status = run(control, ["status", "--dir", repo.path])
    let rows = status.components(separatedBy: "\n").map {
      $0.trimmingCharacters(in: .whitespaces).components(separatedBy: "\t")
    }
    XCTAssertEqual(
      rows.first { $0.first == "kit" }?.last,
      "skills:1 agents:1 mcp:1 hooks:0 diag:4 notes:2")
    XCTAssertEqual(
      rows.filter { $0.first == "skill" }.map { Array($0.dropFirst(4)) },
      [["skills/a/check/SKILL.md", "-"], ["skills/b/check/SKILL.md", "-"]])
    XCTAssertEqual(rows.first { $0.first == "mcp" }?.dropFirst(1).prefix(2), ["off", "skipped"])
    let agents = rows.filter { $0.first == "agent" }
    XCTAssertEqual(
      agents.map { Array($0.dropFirst(4)) },
      [["agents/a/check.md", "-", "-"], ["agents/b/check.md", "-", "-"]])
    let errors = rows.filter { $0.first == "error" }
    XCTAssertEqual(
      errors.map { $0.last?.components(separatedBy: ": ").first },
      [
        "kit:check (skills/a/check/SKILL.md)", "kit:check (skills/b/check/SKILL.md)",
        "kit:check (agents/a/check.md)", "kit:check (agents/b/check.md)",
      ])
    XCTAssertEqual(
      errors.map { $0.dropLast().last },
      ["skillNameCollision", "skillNameCollision", "agentNameCollision", "agentNameCollision"])
    XCTAssertEqual(
      rows.filter { $0.first == "note" }.map { $0.dropLast().last },
      ["unsupportedComponent", "unsupportedMCPField"])
  }

  func testIncompleteCatalogShowsUnknownAndWarnsOnStderr() throws {
    let repo = TestScratch.caseDir.appendingPathComponent("repo")
    try ExtensionCatalogFixture.write("x", to: repo.appendingPathComponent(".orbe/plugins"))
    let control = try startControlProcess()
    XCTAssertEqual(control.orb(["harness", "plugin", "disable", "kit"]).status, 0)

    let outcome = control.orb(["harness", "plugin", "list", "--dir", repo.path])
    XCTAssertEqual(outcome.status, 0, outcome.stderr)
    XCTAssertEqual(
      outcome.stdout.trimmingCharacters(in: .newlines),
      "kit\tunknown\t-\tdisabled\t-\t-\t-\t-\t-\t-\t-\t-")
    XCTAssertTrue(
      outcome.stderr.hasPrefix("warning: catalog is incomplete (repositoryInspection"),
      outcome.stderr)

    let json = control.orb(["harness", "plugin", "list", "--dir", repo.path, "--json"])
    XCTAssertEqual(json.status, 0, json.stderr)
    XCTAssertEqual(json.stderr, "")
  }

  func testHarnessVerbsAreNotExposedThroughOrbeMcp() throws {
    let harnessVerbs = ControlServer.verbs.keys.filter { $0.hasPrefix("harness_") }
    XCTAssertFalse(harnessVerbs.isEmpty)
    let listed = Set(ControlProcess.mcpToolsList().compactMap { $0["name"] as? String })
    XCTAssertFalse(listed.isEmpty)
    XCTAssertTrue(listed.isDisjoint(with: harnessVerbs), "tools/list にハーネスの動詞が出ている")

    for (index, verb) in harnessVerbs.sorted().enumerated() {
      let request: [String: Any] = [
        "jsonrpc": "2.0", "id": index, "method": "tools/call",
        "params": ["name": verb, "arguments": [String: Any]()],
      ]
      let line = try XCTUnwrap(
        String(bytes: try JSONSerialization.data(withJSONObject: request), encoding: .utf8))
      let outcome = ControlProcess.run(
        ControlProcess.executable("orbe-mcp"), [], env: ControlProcess.childEnv(),
        stdin: line + "\n")
      let response = try XCTUnwrap(
        outcome.stdout.split(separator: "\n").first.flatMap {
          try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        }, "\(verb): \(outcome.stdout)")
      let error = response["error"] as? [String: Any]
      XCTAssertEqual(error?["code"] as? Int, -32602, verb)
      XCTAssertEqual(error?["message"] as? String, "unknown tool", verb)
    }
  }
}
