import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// worktree パレットで Issue・PR の行を決定し、その番号と URL を最初の入力として渡すとき（`⌘I` がオン）に、ウィンドウが開く
/// タブの起動コマンド。
///
/// 壊れると何が起きるか: Issue・PR から始めた agent が、何に取り掛かるかを知らないまま起動する。shell のタブに、
/// 最初の入力の文がコマンドとして打ち込まれる。遅れたブランチを、最新化の画面を挟んで開くと、最初の入力が落ちる。
///
/// 重要: 実 NSWindow に SurfaceView を接続するため **libghostty ランタイムを起動する**（GhosttyKit 必須）。
@MainActor
final class WindowControllerPaletteFirstInputTests: OrbeTestCase {
  private var local: String!
  private let issue = WorktreePaletteFirstInput.Subject(
    item: GitHubItemID(repo: "o/n", number: 221)!, kind: .issue)
  private let issueURL = "https://github.com/o/n/issues/221"

  /// bare origin と、origin より遅れた `stale` を持つ clone（`WorktreeCreateBaseTests` と同じ組）を置き、clone を
  /// root にした 0 タブの workspace で起動する。agent はカスタム起動コマンドの 1 つ。
  private func launch() throws -> WindowController {
    let dir = TestScratch.caseDir.appendingPathComponent("orbe-wtinput-\(UUID().uuidString)")
    try WorktreeCreateBaseTests.pair.copy(to: dir)
    local = dir.appendingPathComponent("local").path
    for clone in [local!, dir.appendingPathComponent("other").path] {
      try GitFixtureTemplate.git(
        ["remote", "set-url", "origin", dir.appendingPathComponent("origin.git").path], in: clone)
    }
    var settings = SettingsLayer()
    // 起動コマンドを読む前に、agent のタブがプロセスの終了で閉じないようにする（30 秒で自然に終わる）。
    settings[SettingKeys.agentCommandClaude] = "sleep 30; :"
    settings[SettingKeys.worktreeDir] = "{parent}/wt-{slug}"
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "ws", rootPath: local, activeTab: 0, tabs: [], settingsOverride: settings)
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    return WindowController()
  }

  private enum TargetKind {
    case cli
    case harness
    case shell
  }

  /// パレットを開き、git の一覧が着地するまで待って、起動先を選ぶ。
  private func openPalette(_ wc: WindowController, target kind: TargetKind) throws
    -> WorktreePaletteModel
  {
    wc.showWorktreePalette()
    let palette = try XCTUnwrap(wc.model.worktreePalette)
    XCTAssertTrue(waitUntil(20) { palette.items.contains(where: \.isMain) }, "前提: 一覧が着地する")
    let index: Int? =
      switch kind {
      case .cli:
        palette.targets.firstIndex {
          if case .agent(.cli) = $0 { true } else { false }
        }
      case .harness:
        palette.targets.firstIndex(of: .agent(.harness))
      case .shell:
        palette.targets.firstIndex(of: .shell)
      }
    palette.chooseTarget(at: try XCTUnwrap(index, "起動先 \(kind) が一覧にある"))
    return palette
  }

  /// 本体（メインの worktree）の行が開く行き先（既存の worktree なので、作らずにすぐ開く）。
  private func mainDirectory(_ palette: WorktreePaletteModel) -> WorktreeDestination? {
    guard case .open(let destination)? = palette.items.first(where: \.isMain)?.action else {
      return nil
    }
    return destination
  }

  /// 最初の入力は、起動先が CLI agent または harness のときだけ届き、shell のタブには何も渡さない。
  func testTheFirstInputReachesOnlyAnAgent() throws {
    let wc = try launch()
    defer {
      HarnessEngineTestSupport.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    let agentPalette = try openPalette(wc, target: .cli)
    agentPalette.onExecute(try XCTUnwrap(mainDirectory(agentPalette)), issue)
    XCTAssertTrue(waitUntil(20) { wc.current.tabs.count == 1 }, "CLI agent のタブが開く")
    let agentCommand = try XCTUnwrap(wc.current.tabs.last?.surface?.initialCommand)
    XCTAssertTrue(agentCommand.contains(issueURL), agentCommand)

    let harnessPalette = try openPalette(wc, target: .harness)
    harnessPalette.onExecute(try XCTUnwrap(mainDirectory(harnessPalette)), issue)
    XCTAssertTrue(waitUntil(20) { wc.current.tabs.count == 2 }, "ハーネスタブが開く")
    let harnessTab = try XCTUnwrap(wc.current.tabs.last)
    XCTAssertFalse(harnessTab.isTerminal, "WorktreePalette .agent(.harness) がハーネスタブを開く")
    XCTAssertEqual(
      URL(fileURLWithPath: harnessTab.cwd).standardizedFileURL,
      URL(fileURLWithPath: local).standardizedFileURL)
    let harnessBody = try XCTUnwrap(harnessTab.harnessBody)
    let expectedFirstInput = WorktreePaletteFirstInput.text(for: issue, l10n: wc.localization)
    // 最初の入力で直ちに接続を始める。アダプタが無ければ接続前の診断で失敗し、入力欄へ戻る。
    let heldInput =
      harnessBody.pendingFirstInput?.text ?? harnessBody.hostView.streamModel?.composer.draft
    XCTAssertEqual(heldInput, expectedFirstInput)
    XCTAssertTrue(heldInput?.contains(issueURL) == true)

    let shellPalette = try openPalette(wc, target: .shell)
    shellPalette.onExecute(try XCTUnwrap(mainDirectory(shellPalette)), issue)
    XCTAssertTrue(waitUntil(20) { wc.current.tabs.count == 3 }, "shell のタブが開く")
    let shellCommand = wc.current.tabs.last?.surface?.initialCommand ?? ""
    XCTAssertFalse(shellCommand.contains(issueURL), shellCommand)
  }

  /// 遅れたブランチで最新化の画面を挟んでも、決定の時点の最初の入力で agent が起動する。
  func testTheFirstInputSurvivesTheRefreshScreen() throws {
    let wc = try launch()
    defer {
      HarnessEngineTestSupport.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let palette = try openPalette(wc, target: .cli)

    palette.onExecute(.localBranch(name: "stale"), issue)
    XCTAssertTrue(waitUntil(30) { palette.refresh != nil }, "前提: 最新化の画面へ入る")
    palette.confirmRefresh(.asIs)

    XCTAssertTrue(waitUntil(30) { wc.current.tabs.count == 1 }, "stale の worktree でタブが開く")
    let command = try XCTUnwrap(wc.current.tabs.last?.surface?.initialCommand)
    XCTAssertTrue(command.contains(issueURL), command)
  }
}
