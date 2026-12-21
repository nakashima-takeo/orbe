import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 実 `orb harness`（`orbe-cli`）を子プロセスで起動し、実 `WindowController` の設定 DB を読み書きできること、構文の誤りが
/// socket に触れず exit 2 になること、人向けの出力の無害化と不完全の警告、`orbe-mcp` がハーネスの動詞を一切出さないことを固定する。
///
/// 壊れると何が起きるか: CLI が組み立てる method 名・params のキーと値（`scope`・`enabled: null`・`chain`）はここでしか検証できない。
/// `unset` が `enabled: false` を送ると exit 0 のまま無効化が書かれる。未信頼のリポジトリの説明が表に偽の行や列を差し込む。
/// プラグインの一覧を読めなかったとき、使用中かもしれない設定が警告なく並び、掃除のつもりで消される。ハーネスの動詞が MCP に漏れると、AI が設定や信頼を
/// 書き換えられる。
///
/// 重要: 実 `NSWindow` に `SurfaceView` を接続する（GhosttyKit 必須）。純ロジック検証ではない。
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
      run(["plugin", "list"]), "kit\torphaned\t-\tdisabled(ws)\t-\t-\t-\t-\t-\t-",
      "カタログに無いプラグインの設定を確認できる")
    XCTAssertEqual(
      run(["plugin", "enable", "kit", "--workspace", "current"]),
      "ok: kit enabled [workspace:\(workspace)]")
    XCTAssertEqual(run(["plugin", "list"]), "kit\torphaned\t-\tenabled(ws)\t-\t-\t-\t-\t-\t-")
    XCTAssertEqual(
      run(["plugin", "unset", "kit", "--workspace", workspace]),
      "unset: kit [workspace:\(workspace)] (effective: enabled)")
    XCTAssertEqual(run(["plugin", "list"]), "")

    XCTAssertEqual(
      run(["priority", "set", "claude:opus", "codex:gpt-5", "--role", "review"]),
      "ok: role review = claude:opus,codex:gpt-5 [global]")
    XCTAssertEqual(
      run(["priority", "list"]),
      "default\t-\t-\tunset\t-\t-\nreview\torphaned\tclaude:opus,codex:gpt-5\tglobal\t"
        + "claude:opus,codex:gpt-5\t-")
    XCTAssertEqual(
      run(["priority", "set", "--empty", "--workspace", workspace]),
      "ok: default = (empty) [workspace:\(workspace)]")
    XCTAssertEqual(run(["priority", "unset", "--role", "review"]), "unset: role review [global]")
    XCTAssertEqual(
      run(["priority", "list"]), "default\t-\t-\tworkspace\t-\t(empty)", "WS の空の上書きは (empty)")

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

  /// 同じリポジトリに `directory` と `git` の信頼が併存するとき、`trust list` のパスで取り消すと、なお効いている `git` の
  /// 信頼とそれを取り消すコマンドを案内する。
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
  }

  /// `--workspace <id>` は読取も書込もその WS を対象にし、アクティブ WS の上書きと混ざらない。
  func testWorkspaceFlagTargetsTheNamedBackgroundWorkspace() throws {
    let control = try startControlProcess()
    let background = try XCTUnwrap(
      control.target.controlListWorkspaces().first { $0["name"] as? String == "background" }?["id"]
        as? String)

    XCTAssertEqual(
      run(control, ["plugin", "disable", "kit", "--workspace", background]),
      "ok: kit disabled [workspace:\(background)]")
    XCTAssertEqual(
      run(control, ["plugin", "list", "--workspace", background]),
      "kit\torphaned\t-\tdisabled(ws)\t-\t-\t-\t-\t-\t-", "指定した背景 WS の上書きを読む")
    XCTAssertEqual(run(control, ["plugin", "list"]), "", "背景 WS の上書きはアクティブ WS に混ざらない")
    XCTAssertEqual(
      run(control, ["plugin", "unset", "kit", "--workspace", background]),
      "unset: kit [workspace:\(background)] (effective: enabled)")
  }

  /// 構文の誤りは Orbe が起動していなくても usage エラー（exit 2）になり、`--help` は exit 0。
  func testSyntaxErrorsExitTwoWithoutTheServer() {
    let refused: [[String]] = [
      ["status", "--workspace", "main"],
      ["role", "list", "--dir", "repo"],
      ["plugin", "list", "--dir", "~/repo"],
      ["plugin", "enable"],
      ["priority", "set"],
      ["priority", "set", "--empty"],
      ["priority", "set", "--empty", "claude:opus", "--workspace", "current"],
      ["priority", "set", "claude:"],
      ["priority", "set", ":opus"],
      ["priority", "set", "opus"],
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

  /// 未信頼のリポジトリの `.orbe/` から読んだ説明に改行やタブがあっても、人向けの表は 1 要素 1 行の列のまま。
  func testHumanOutputKeepsRowsAndColumnsAgainstUntrustedText() throws {
    let repo = TestScratch.caseDir.appendingPathComponent("repo")
    try ExtensionCatalogFixture.roles(
      in: repo.appendingPathComponent(".orbe"),
      #"{"writer": {"description": "a\nreview\torphaned\tforged"}}"#)
    let control = try startControlProcess()

    let outcome = control.orb(["harness", "role", "list", "--dir", repo.path])
    XCTAssertEqual(outcome.status, 0, outcome.stderr)
    let lines = outcome.stdout.split(separator: "\n", omittingEmptySubsequences: false)
    XCTAssertEqual(lines.count, 2, "1 行と末尾の改行だけ: \(outcome.stdout.debugDescription)")
    let cells = lines[0].split(separator: "\t", omittingEmptySubsequences: false)
    XCTAssertEqual(cells.count, 7, outcome.stdout.debugDescription)
    XCTAssertEqual(cells.first, "writer")
    XCTAssertTrue(
      cells.last?.hasPrefix("a review orphaned forged") == true, String(cells.last ?? ""))
  }

  /// プラグインの一覧が読めないと、DB に残る設定は `orphaned` ではなく `unknown` と出て、stderr に 1 行警告する
  /// （`--json` では警告しない）。
  func testIncompleteCatalogShowsUnknownAndWarnsOnStderr() throws {
    let repo = TestScratch.caseDir.appendingPathComponent("repo")
    try ExtensionCatalogFixture.write("x", to: repo.appendingPathComponent(".orbe/plugins"))
    let control = try startControlProcess()
    XCTAssertEqual(control.orb(["harness", "plugin", "disable", "kit"]).status, 0)

    let outcome = control.orb(["harness", "plugin", "list", "--dir", repo.path])
    XCTAssertEqual(outcome.status, 0, outcome.stderr)
    XCTAssertEqual(
      outcome.stdout.trimmingCharacters(in: .newlines),
      "kit\tunknown\t-\tdisabled\t-\t-\t-\t-\t-\t-")
    XCTAssertTrue(
      outcome.stderr.hasPrefix("warning: catalog is incomplete (repositoryInspection"),
      outcome.stderr)

    let json = control.orb(["harness", "plugin", "list", "--dir", repo.path, "--json"])
    XCTAssertEqual(json.status, 0, json.stderr)
    XCTAssertEqual(json.stderr, "")
  }

  /// `orbe-mcp` の `tools/list` にハーネスの動詞は無く、`tools/call` で名指ししても `-32602 unknown tool` で拒否する。
  func testHarnessVerbsAreNotExposedThroughOrbeMcp() throws {
    let harnessVerbs = ControlServer.verbs.keys.filter { $0.hasPrefix("harness_") }
    XCTAssertEqual(harnessVerbs.count, 8)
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
