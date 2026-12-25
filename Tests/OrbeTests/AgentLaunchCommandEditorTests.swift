import XCTest

@testable import Orbe

@MainActor
final class AgentLaunchCommandEditorTests: OrbeTestCase {

  func testInitialTabAndEffectivePrefillForGlobalAndWorkspaceScopes() {
    let globalEditor = AgentLaunchCommandEditorModel(
      scope: .global, initialAgent: "codex",
      globalCommands: ["claude": "ENV=1 claude"], workspaceCommands: [:])
    XCTAssertEqual(globalEditor.activeAgent, "codex")
    XCTAssertEqual(globalEditor.drafts["claude"], "ENV=1 claude")
    XCTAssertEqual(globalEditor.drafts["codex"], "codex --no-daemon", "未設定は既定コマンドをプリフィル")
    XCTAssertEqual(globalEditor.drafts["agy"], "agy --dangerously-skip-permissions")
    XCTAssertEqual(globalEditor.indicator(for: "claude"), .saved)
    XCTAssertEqual(globalEditor.indicator(for: "codex"), .none)

    let wsEditor = AgentLaunchCommandEditorModel(
      scope: .workspace, initialAgent: "unknown",
      globalCommands: ["claude": "GLOBAL=1 claude"],
      workspaceCommands: ["codex": "WS=1 codex --no-daemon"])
    XCTAssertEqual(wsEditor.activeAgent, "claude", "未対応 initialAgent は claude へフォールバック")
    XCTAssertEqual(wsEditor.drafts["claude"], "GLOBAL=1 claude", "WS 未上書きは global 値をプリフィル")
    XCTAssertEqual(wsEditor.drafts["codex"], "WS=1 codex --no-daemon", "WS 上書き済はその値")
    XCTAssertEqual(
      wsEditor.drafts["agy"], "agy --dangerously-skip-permissions", "両方未設定は既定コマンド")
    XCTAssertEqual(wsEditor.indicator(for: "claude"), .none, "WS 継承中は保存印を付けない")
    XCTAssertEqual(wsEditor.indicator(for: "codex"), .saved)
  }

  func testSwitchingTabsPreservesPerTabDraftsAndIndicatorPriority() {
    let editor = AgentLaunchCommandEditorModel(
      scope: .global, initialAgent: "claude",
      globalCommands: ["claude": "SAVED=1 claude"], workspaceCommands: [:])
    var focusRequests = 0
    editor.onRequestFocus = { focusRequests += 1 }

    editor.currentDraft = "DRAFT=1 claude"
    XCTAssertEqual(editor.indicator(for: "claude"), .dirty, "編集中の保存済みタブは dirty が勝つ")

    editor.cycleTab(forward: true)
    XCTAssertEqual(editor.activeAgent, "codex")
    XCTAssertEqual(editor.indicator(for: "claude"), .dirty, "他タブへ移っても下書きと印は残る")
    editor.currentDraft = "codex --no-daemon --model o3"

    editor.cycleTab(forward: false)
    XCTAssertEqual(editor.activeAgent, "claude")
    XCTAssertEqual(editor.currentDraft, "DRAFT=1 claude")

    editor.cycleTab(forward: false)
    XCTAssertEqual(editor.activeAgent, "agy", "先頭からの逆順巡回は末尾 agy へ回る")
    XCTAssertEqual(focusRequests, 3)
  }

  func testConfirmSavesNormalizedValueAndStaysOnScreenWhileNoopWhenUnchanged() {
    let editor = AgentLaunchCommandEditorModel(
      scope: .global, initialAgent: "claude", globalCommands: [:], workspaceCommands: [:])
    var applied: [SettingChange] = []
    editor.onApply = { applied.append($0) }

    editor.confirm()
    XCTAssertTrue(applied.isEmpty, "未変更の確定は何も書かない")
    XCTAssertNil(editor.feedback)

    editor.currentDraft = "  FOO=1 claude  "
    let revBefore = editor.syncRevision
    editor.confirm()

    XCTAssertEqual(applied, [SettingChange(SettingKeys.agentCommandClaude, "FOO=1 claude")])
    XCTAssertEqual(editor.currentDraft, "FOO=1 claude", "確定後は正規化値に揃う")
    XCTAssertFalse(editor.isDirty(for: "claude"))
    XCTAssertEqual(editor.indicator(for: "claude"), .saved)
    XCTAssertEqual(editor.feedback, .saved)
    XCTAssertNotEqual(editor.syncRevision, revBefore, "確定で外部同期世代を進める")

    editor.currentDraft = "FOO=2 claude"
    XCTAssertNil(editor.feedback, "次の編集で保存済みバッジは消える")
  }

  func testConfirmRejectsSyntaxErrorsFromLiveAndSecondStageWhileAllowingWarnings() {
    let editor = AgentLaunchCommandEditorModel(
      scope: .global, initialAgent: "codex", globalCommands: [:], workspaceCommands: [:])
    var applied: [SettingChange] = []
    editor.onApply = { applied.append($0) }

    editor.currentDraft = "codex 'unclosed"
    XCTAssertEqual(editor.displayedError, .unclosedSingleQuote)
    XCTAssertTrue(editor.displayedWarnings.isEmpty, "エラー表示中は警告を出さない")
    editor.confirm()
    XCTAssertTrue(applied.isEmpty, "第 1 段エラーでは保存しない")

    editor.currentDraft = "if true; then codex"
    XCTAssertNil(editor.liveInspection?.error, "第 1 段は通過する POSIX 構文誤り")
    editor.confirm()
    XCTAssertTrue(applied.isEmpty, "第 2 段 /bin/sh -n で拒否し保存しない")
    XCTAssertEqual(editor.displayedError, .shellSyntax)

    editor.currentDraft = "direnv allow && codex"
    XCTAssertNil(editor.displayedError, "編集すると保存時エラーが消える")
    XCTAssertEqual(
      editor.displayedWarnings, [.missingRequiredArgument("--no-daemon"), .compoundCommand])
    editor.confirm()
    XCTAssertEqual(
      applied, [SettingChange(SettingKeys.agentCommandCodex, "direnv allow && codex")],
      "警告は確定を妨げない")
  }

  func testEmptyConfirmAndResetClearSavedValueAndPreviewShowsLandingCommand() {
    let editor = AgentLaunchCommandEditorModel(
      scope: .workspace, initialAgent: "claude",
      globalCommands: ["claude": "GLOBAL=1 claude"],
      workspaceCommands: ["claude": "WS=1 claude"])
    var applied: [SettingChange] = []
    editor.onApply = { applied.append($0) }

    editor.currentDraft = "   "
    XCTAssertTrue(editor.isDraftEmpty)
    XCTAssertNil(editor.displayedError, "空・空白のみは解除予定なので構文エラーを出さない")
    XCTAssertEqual(editor.previewCommand, "GLOBAL=1 claude", "空の間のプレビューは着地先を見せる")

    editor.confirm()
    XCTAssertEqual(applied, [SettingChange(SettingKeys.agentCommandClaude, nil)])
    XCTAssertEqual(editor.currentDraft, "GLOBAL=1 claude")
    XCTAssertEqual(editor.feedback, .resetToInherited)
    XCTAssertFalse(editor.canReset, "保存値なし・未変更ではリセット不可")

    applied.removeAll()
    editor.currentDraft = "\n"
    XCTAssertFalse(editor.isDraftEmpty, "改行は空扱いしない")
    XCTAssertEqual(editor.displayedError, .controlCharacter)
    editor.currentDraft = ""
    editor.confirm()
    XCTAssertTrue(applied.isEmpty, "保存値が無ければ空確定は onApply を呼ばない")
    XCTAssertEqual(editor.currentDraft, "GLOBAL=1 claude")
    XCTAssertNil(editor.feedback)

    let globalEditor = AgentLaunchCommandEditorModel(
      scope: .global, initialAgent: "claude",
      globalCommands: ["claude": "CUSTOM=1 claude"], workspaceCommands: [:])
    var globalApplied: [SettingChange] = []
    globalEditor.onApply = { globalApplied.append($0) }
    globalEditor.reset()
    XCTAssertEqual(globalApplied, [SettingChange(SettingKeys.agentCommandClaude, nil)])
    XCTAssertEqual(globalEditor.currentDraft, "claude")
    XCTAssertEqual(globalEditor.feedback, .resetToDefault)
  }

  func testWorkspaceOverrideMatchingDefaultCommandIsSavedNotCollapsed() {
    let editor = AgentLaunchCommandEditorModel(
      scope: .workspace, initialAgent: "claude",
      globalCommands: ["claude": "GLOBAL=1 claude"], workspaceCommands: [:])
    var applied: [SettingChange] = []
    editor.onApply = { applied.append($0) }

    editor.currentDraft = "claude"
    editor.confirm()
    XCTAssertEqual(
      applied, [SettingChange(SettingKeys.agentCommandClaude, "claude")],
      "既定コマンドと同じ文字列でも WS 上書きとして明示保存する")
    XCTAssertTrue(editor.hasSavedValue(for: "claude"))
  }

  func testSurroundingASCIISpacesOnlyStayCleanAndNormalizeOnConfirmWithoutApplying() {
    let editor = AgentLaunchCommandEditorModel(
      scope: .global, initialAgent: "claude",
      globalCommands: ["codex": "SAVED=1 codex --no-daemon"], workspaceCommands: [:])
    var applied: [SettingChange] = []
    editor.onApply = { applied.append($0) }

    editor.currentDraft = "  claude  "
    XCTAssertFalse(editor.isDirty(for: "claude"), "前後スペースのみの差分は dirty にしない")
    XCTAssertEqual(editor.indicator(for: "claude"), .none)
    XCTAssertFalse(editor.canReset)

    let revBefore = editor.syncRevision
    editor.confirm()
    XCTAssertTrue(applied.isEmpty, "前後スペースのみ差分の確定は onApply を呼ばない")
    XCTAssertEqual(editor.currentDraft, "claude", "確定で入力欄だけ基準値へ正規化する")
    XCTAssertNotEqual(editor.syncRevision, revBefore, "正規化で syncRevision を進める")
    XCTAssertNil(editor.feedback)

    editor.selectTab("codex")
    editor.currentDraft = "  SAVED=1 codex --no-daemon  "
    XCTAssertFalse(editor.isDirty(for: "codex"))
    XCTAssertEqual(editor.indicator(for: "codex"), .saved)
    let codexRev = editor.syncRevision
    editor.confirm()
    XCTAssertTrue(applied.isEmpty)
    XCTAssertEqual(editor.currentDraft, "SAVED=1 codex --no-daemon")
    XCTAssertNotEqual(editor.syncRevision, codexRev)

    editor.selectTab("claude")
    editor.currentDraft = "claude\n"
    XCTAssertTrue(editor.isDirty(for: "claude"))
    XCTAssertEqual(editor.indicator(for: "claude"), .dirty)
    XCTAssertEqual(editor.displayedError, .controlCharacter)
  }
}
