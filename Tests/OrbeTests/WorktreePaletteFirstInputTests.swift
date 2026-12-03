import OrbeTestSupport
import XCTest

@testable import Orbe

/// パレットから始める agent への最初の入力（`WorktreePaletteFirstInput`）。Issue・PR は番号と URL だけを UI の言語で
/// 組み、自然文は打ったまま渡し、shell には何も渡さない。どれも agent の起動コマンドに 1 語として入り、実行されない。
///
/// 壊れると何が起きるか: Issue の本文に書かれた指示が、利用者の発言として確認なしで動く agent に実行される。自然文の中の
/// `$(…)` が、agent を起動するシェルで実行される。shell のタブに、存在しないコマンドとして文が打ち込まれる。
final class WorktreePaletteFirstInputTests: OrbeTestCase {
  private let item = GitHubItemID(repo: "o/n", number: 221)!

  private func agent(_ command: String, path: String = "/bin/x") -> WorktreePaletteTarget {
    .agent(ResolvedAgent(command: command, source: .detected(path: path)))
  }

  func testAnIssueAndAPullRequestPointToTheItemWithoutItsText() {
    let l10n = LocalizationStore(language: .ja)
    XCTAssertEqual(
      WorktreePaletteFirstInput.text(
        for: .item(item, kind: .issue), target: agent("claude"), l10n: l10n),
      "Issue #221 に取り掛かってください。内容は gh で読んでください: https://github.com/o/n/issues/221")
    XCTAssertEqual(
      WorktreePaletteFirstInput.text(
        for: .item(item, kind: .pr), target: agent("claude"), l10n: l10n),
      "PR #221 のブランチです。内容は gh で読んでください: https://github.com/o/n/pull/221")
  }

  func testNaturalTextIsPassedTrimmedAndBlankTextPassesNothing() {
    let l10n = LocalizationStore(language: .en)
    XCTAssertEqual(
      WorktreePaletteFirstInput.text(
        for: .text("  ログインを直す\n"), target: agent("codex"), l10n: l10n), "ログインを直す")
    XCTAssertNil(
      WorktreePaletteFirstInput.text(for: .text(" \n "), target: agent("codex"), l10n: l10n))
  }

  func testShellGetsNoFirstInput() {
    let l10n = LocalizationStore(language: .ja)
    for subject: WorktreePaletteFirstInput.Subject in [.item(item, kind: .issue), .text("直す")] {
      XCTAssertNil(WorktreePaletteFirstInput.text(for: subject, target: .shell, l10n: l10n))
    }
  }

  /// claude・codex・agy のどれでも、最初の入力は起動コマンドの最後の 1 語として届き、中のコマンドは実行されない。
  func testTheFirstInputReachesEachCLIAsOneWordWithoutRunningAnything() throws {
    let dir = TestScratch.caseDir.appendingPathComponent("run")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let received = dir.appendingPathComponent("received").path
    let cli = dir.appendingPathComponent("cli").path
    try "#!/bin/sh\nfor last; do :; done\nprintf %s \"$last\" > \"\(received)\"\n"
      .write(toFile: cli, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli)
    let typed = "直して\nit's $(touch pwned) `touch pwned2`; \"x\""
    let l10n = LocalizationStore(language: .ja)

    for command in ["claude", "codex", "agy"] {
      for subject: WorktreePaletteFirstInput.Subject in [.item(item, kind: .pr), .text(typed)] {
        let target = agent(command, path: cli)
        guard case .agent(let resolved) = target else { return XCTFail("前提: agent の起動先になる") }
        let input = try XCTUnwrap(
          WorktreePaletteFirstInput.text(for: subject, target: target, l10n: l10n))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", AgentCatalog.startCommand(resolved, firstInput: input)]
        process.currentDirectoryURL = dir
        try process.run()
        process.waitUntilExit()

        XCTAssertEqual(try String(contentsOfFile: received, encoding: .utf8), input, command)
        XCTAssertEqual(
          try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted(),
          ["cli", "received"], "\(command): 入力の中のコマンドは実行されない")
      }
    }
  }
}
