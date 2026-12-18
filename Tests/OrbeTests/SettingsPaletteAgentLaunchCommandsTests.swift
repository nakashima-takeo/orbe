import XCTest

@testable import Orbe

/// 設定パレットにおける「エージェントの起動コマンド」集約行・絞り込み・潜り/戻り復元・WS `⌫` 一括解除・
/// デフォルトエージェント候補の動的更新・chrome 同期の検証。
///
/// 壊れると何が起きるか: root 行の差し込みで後続設定行の戻り位置がずれる。workspace スコープの `⌫` で
/// 上書きが消えない、あるいは global 側を消してしまう。起動コマンドを登録した直後にデフォルトエージェント
/// 候補へ現れずパレットを開き直す羽目になる。通知音サブパレットの `⇧⇥` の扱いが巻き添えで壊れる。
@MainActor
final class SettingsPaletteAgentLaunchCommandsTests: OrbeTestCase {

  private func makePalette(
    global: SettingsLayer = SettingsLayer(),
    override: SettingsLayer = SettingsLayer(),
    scope: SettingsScope = .global,
    agents: [String] = ["claude", "codex", "agy"]
  ) -> SettingsPaletteModel {
    SettingsPaletteModel(
      values: ScopedSettingsValues(scope: scope, global: global, override: override),
      fontNames: ["Menlo"], agents: agents,
      localization: LocalizationStore(language: .ja))
  }

  /// root の `デフォルトエージェント` 直下に `エージェントの起動コマンド` が置かれ、
  /// 現在値要約・WS 継承・global の WS 上書き注記・ラベル絞り込みが仕様どおり動く。
  func testRootRowPlacementSummaryScopeNotesAndFilter() {
    var global = SettingsLayer()
    global[SettingKeys.agentCommandClaude] = "G=1 claude"
    var override = SettingsLayer()
    override[SettingKeys.agentCommandCodex] = "W=1 codex --no-daemon"

    let globalPalette = makePalette(global: global, override: override, scope: .global)
    let defaultIdx = globalPalette.rootRowIndex(for: .defaultAgent)!
    let cmdIdx = defaultIdx + 1
    let globalRow = globalPalette.render.rows[cmdIdx]
    XCTAssertTrue(globalRow.label.contains("エージェントの起動コマンド"))
    XCTAssertTrue(globalRow.label.contains("カスタム（claude）"), globalRow.label)
    XCTAssertEqual(globalRow.detail, "（この WS では codex を上書き）")
    XCTAssertFalse(globalRow.inherited)

    let wsPalette = makePalette(global: global, override: override, scope: .workspace)
    let wsRow = wsPalette.render.rows[cmdIdx]
    XCTAssertTrue(wsRow.label.contains("カスタム（claude, codex）"), wsRow.label)
    XCTAssertFalse(wsRow.inherited, "1 件以上上書きがあれば通常色")
    XCTAssertNil(wsRow.detail)

    let wsInherited = makePalette(global: global, override: SettingsLayer(), scope: .workspace)
    XCTAssertTrue(wsInherited.render.rows[cmdIdx].inherited, "3 社とも未上書きなら継承淡色")
    XCTAssertEqual(wsInherited.render.rows[cmdIdx].detail, "（継承）")

    // ラベル絞り込みでヒットし、現在値文字列ではヒットしない。
    globalPalette.render.query = "起動コマンド"
    globalPalette.render.onQueryChange()
    XCTAssertEqual(globalPalette.render.rows.count, 2)
    XCTAssertTrue(globalPalette.render.rows[0].sectionHeader)
    XCTAssertEqual(globalPalette.render.selected, 1)
    XCTAssertTrue(globalPalette.render.rows[1].label.contains("エージェントの起動コマンド"))

    for valueText in ["カスタム", "G=1"] {
      globalPalette.render.query = valueText
      globalPalette.render.onQueryChange()
      XCTAssertEqual(globalPalette.render.rows.count, 1, "現在値文字列は絞り込みにヒットしない: \(valueText)")
      XCTAssertFalse(globalPalette.render.rows[0].enabled, "0 件情報行になる: \(valueText)")
    }
  }

  /// 潜り→未保存下書き→Esc 戻りで下書きと chrome 装飾が破棄され、元の行へ選択が戻る。
  /// 絞り込み後の潜り・戻りや、集約行より後ろの設定行（例: エージェント状態アイコン）からの戻り位置もずれない。
  func testDrillInAndEscapeDiscardDraftsAndRestoreSelectionAcrossRootRows() {
    let p = makePalette()
    let totalRootRows = p.render.rows.count
    let cmdIdx = p.rootRowIndex(for: .defaultAgent)! + 1
    p.render.selected = cmdIdx
    p.render.onActivate()

    let editor = p.agentLaunchCommandEditor
    XCTAssertNotNil(editor)
    XCTAssertNotNil(p.render.customBody)
    editor?.currentDraft = "UNSAVED=1 claude"

    p.render.onEscape()
    XCTAssertNil(p.agentLaunchCommandEditor, "Esc で下書きを破棄する")
    XCTAssertNil(p.render.customBody)
    XCTAssertTrue(p.render.headerPills.isEmpty, "root 復帰後はヘッダスコープピルを消す")
    XCTAssertTrue(p.render.segments.isEmpty, "root 復帰後はセグメントを消す")
    XCTAssertEqual(p.render.selected, cmdIdx, "元の起動コマンド行へ選択を復元する")

    // 絞り込み中（selected = 1・見出し直下）から潜って Esc で戻ると、クエリ解除後の元の起動コマンド行へ選択が戻る。
    p.render.query = "起動コマンド"
    p.render.onQueryChange()
    XCTAssertEqual(p.render.rows.count, 2)
    XCTAssertEqual(p.render.selected, 1)
    p.render.onActivate()
    XCTAssertNotNil(p.agentLaunchCommandEditor)
    p.render.onEscape()
    XCTAssertEqual(p.render.query, "")
    XCTAssertEqual(p.render.rows.count, totalRootRows, "全 root 行が復元される")
    XCTAssertEqual(p.render.selected, cmdIdx, "絞り込み前インデックスではなく起動コマンド行へ戻る")

    // 集約行の後ろにあるエージェント状態アイコン行でも戻り位置がずれない。
    let trailingIdx = p.rootRowIndex(for: .agentStateIcons)!
    XCTAssertGreaterThan(trailingIdx, cmdIdx, "前提: 集約行より後ろに並ぶ設定行を対象にする")
    p.render.selected = trailingIdx
    p.render.onActivate()
    p.render.onEscape()
    XCTAssertEqual(p.render.selected, trailingIdx, "集約行より後ろの設定行でも戻り位置が一致する")
  }

  /// workspace スコープの root で `⌫` を押すと上書き中の全エージェントを一括解除する。
  /// global スコープや上書き 0 件時は no-op。
  func testWorkspaceBackspaceClearsAllOverriddenAgentLaunchCommandsOnly() {
    var override = SettingsLayer()
    override[SettingKeys.agentCommandClaude] = "W=1 claude"
    override[SettingKeys.agentCommandAgy] = "W=1 agy --dangerously-skip-permissions"

    let ws = makePalette(override: override, scope: .workspace)
    var applied: [(SettingChange, SettingsScope)] = []
    ws.onApply = { applied.append(($0, $1)) }
    let cmdIdx = ws.rootRowIndex(for: .defaultAgent)! + 1
    ws.render.selected = cmdIdx

    ws.render.onDelete()
    XCTAssertEqual(
      applied.map(\.0),
      [
        SettingChange(SettingKeys.agentCommandClaude, nil),
        SettingChange(SettingKeys.agentCommandAgy, nil),
      ], "上書き中のエージェントを supported 順で一括解除する")
    XCTAssertEqual(applied.map(\.1), [.workspace, .workspace])
    XCTAssertTrue(ws.render.rows[cmdIdx].inherited, "一括解除後は継承表示へ戻る")

    // 上書き 0 件での ⌫ と global スコープの ⌫ は何も書かない。
    applied.removeAll()
    ws.render.onDelete()
    XCTAssertTrue(applied.isEmpty, "上書き 0 件の ⌫ は no-op")

    var global = SettingsLayer()
    global[SettingKeys.agentCommandClaude] = "G=1 claude"
    let gl = makePalette(global: global, override: override, scope: .global)
    var globalApplied: [SettingChange] = []
    gl.onApply = { change, _ in globalApplied.append(change) }
    gl.render.selected = cmdIdx
    gl.render.onDelete()
    XCTAssertTrue(globalApplied.isEmpty, "global スコープの ⌫ は何もしない")
  }

  /// PATH 未検出でもパレット内でカスタム起動コマンドを保存・解除すると、
  /// 閉じずにそのまま `デフォルトエージェント` の候補・現在値へ即時反映される。
  func testSavingAndClearingLaunchCommandUpdatesDefaultAgentCandidatesLive() {
    let p = makePalette(agents: [])
    let defaultIdx = p.rootRowIndex(for: .defaultAgent)!
    XCTAssertTrue(
      p.render.rows[defaultIdx].label.contains("harness"), "前提: 外部 CLI ゼロ時は harness へ解決")

    p.render.selected = defaultIdx + 1
    p.render.onActivate()
    p.agentLaunchCommandEditor?.selectTab("codex")
    p.agentLaunchCommandEditor?.currentDraft = "mise exec -- codex --no-daemon"
    p.render.onActivate()
    p.render.onEscape()

    XCTAssertTrue(
      p.render.rows[defaultIdx].label.contains("codex"),
      "保存直後にデフォルトエージェントの解決値へ即反映される")
    p.render.selected = defaultIdx
    p.render.onActivate()
    XCTAssertEqual(
      p.render.rows.map(\.label), ["● codex", "  harness"], "デフォルトエージェント候補にも即現れる")
    p.render.onEscape()

    // 解除すると再びハーネスへ戻る。
    p.render.selected = defaultIdx + 1
    p.render.onActivate()
    p.agentLaunchCommandEditor?.reset()
    p.render.onEscape()
    XCTAssertTrue(p.render.rows[defaultIdx].label.contains("harness"))
  }

  /// 編集画面のセグメント印・ヘッダスコープピル（WS 上書き時 accent）が編集・確定に追従し、
  /// 通知音サブパレットの `⇧⇥` は従来どおり非消費を維持する。
  func testEditorChromeSyncsSegmentsAndHeaderPillsAndSoundBacktabStaysUnconsumed() {
    let ws = makePalette(scope: .workspace)
    let cmdIdx = ws.rootRowIndex(for: .defaultAgent)! + 1
    ws.render.selected = cmdIdx
    ws.render.onActivate()

    XCTAssertEqual(ws.render.headerPills.map(\.accent), [false], "未上書き WS ピルは強調なし")
    XCTAssertEqual(ws.render.segments.map(\.indicator), [.none, .none, .none])

    ws.agentLaunchCommandEditor?.currentDraft = "WS=1 claude"
    XCTAssertEqual(ws.render.segments[0].indicator, .dirty, "編集で輪ドットへ同期")
    ws.render.onActivate()
    XCTAssertEqual(ws.render.segments[0].indicator, .saved, "確定で塗り丸へ同期")
    XCTAssertEqual(ws.render.headerPills.map(\.accent), [true], "WS 上書き中は強調ピルへ同期")

    XCTAssertTrue(ws.render.onTab(), "編集画面の Tab は消費して次タブへ進む")
    XCTAssertEqual(ws.agentLaunchCommandEditor?.activeAgent, "codex")
    XCTAssertTrue(ws.render.onBacktab(), "編集画面の Shift+Tab は消費して前タブへ戻る")
    XCTAssertEqual(ws.agentLaunchCommandEditor?.activeAgent, "claude")

    ws.render.onTapSegment(2)
    XCTAssertEqual(ws.agentLaunchCommandEditor?.activeAgent, "agy", "セグメントクリックでタブを切り替える")
    XCTAssertTrue(ws.render.segments[2].active)
    ws.render.onTapSegment(99)
    XCTAssertEqual(ws.agentLaunchCommandEditor?.activeAgent, "agy", "範囲外セグメント index で落ちず維持する")
    ws.render.onEscape()

    let soundIdx = ws.rootRowIndex(for: .notificationSound)!
    ws.render.selected = soundIdx
    ws.render.onActivate()
    XCTAssertFalse(ws.render.onBacktab(), "通知音サブパレットの Shift+Tab は非消費を維持")
  }

  /// `.agentLaunchCommands` へ潜った状態のまま Esc を通らずパレットを閉じた（破棄した）とき、
  /// `customBody` 経由の循環参照でモデル一式がリークしない。
  func testClosingWithoutEscapeReleasesPaletteAndEditorWithoutRetainCycle() {
    weak var weakSettings: SettingsPaletteModel?
    weak var weakRender: PaletteModel?
    weak var weakEditor: AgentLaunchCommandEditorModel?
    autoreleasepool {
      let p = makePalette()
      weakSettings = p
      weakRender = p.render
      p.render.selected = p.rootRowIndex(for: .defaultAgent)! + 1
      p.render.onActivate()
      weakEditor = p.agentLaunchCommandEditor
      XCTAssertNotNil(weakEditor)
      XCTAssertNotNil(p.render.customBody)
    }
    XCTAssertNil(weakSettings, "SettingsPaletteModel が循環参照でリークしない")
    XCTAssertNil(weakRender, "PaletteModel が customBody 経由の循環参照でリークしない")
    XCTAssertNil(weakEditor, "AgentLaunchCommandEditorModel がリークしない")
  }
}
