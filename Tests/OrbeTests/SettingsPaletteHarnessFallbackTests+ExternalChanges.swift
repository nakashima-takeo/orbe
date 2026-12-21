import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 設定パレットを開いている間に、別の画面や `orb harness` から優先順が変わったときの追従——root の
/// `ハーネスのフォールバック` 行の要約と、編集先を失った検索ピッカーの自動クローズ——を守る。
extension SettingsPaletteHarnessFallbackTests {
  private var pickerPlaceholder: String {
    L10n.string(.settingsHarnessFallbackPickerPlaceholder, .ja)
  }

  /// 本番の `HarnessRuntime` と同じく、設定 DB の変更を判定材料の変更リビジョンへ伝える。
  private func wirePolicySignals(_ store: HarnessConfigStore, _ context: HarnessSettingsContext) {
    _ = store.addChangeObserver { [signals = context.policySignals] _ in signals.bump() }
  }

  /// root 表示中に外部から優先順が変わると、`ハーネスのフォールバック` 行の要約が即座に追従する。
  func testRootRowFollowsExternalPriorityChanges() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    try store.setGlobalFallbackPriority([opus], scope: .global)
    try store.setGlobalFallbackPriority([gpt], scope: .workspace(workspaceId))
    let palette = SettingsPaletteModel(
      values: ScopedSettingsValues(scope: .workspace, override: SettingsLayer()),
      fontNames: ["Menlo"], agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: .ja),
      harnessContext: makeContext(store: store), workspaceId: workspaceId)
    palette.startHarnessExtensionScan()
    let session = try XCTUnwrap(palette.harnessSession?.extensionSummary)
    XCTAssertTrue(waitUntil { !session.isScanning }, "前提: 初回集計による再描画を済ませておく")
    let index = try XCTUnwrap(palette.rootRowIndex(for: .harnessFallback))
    let label = { palette.render.rows[index].label }
    XCTAssertEqual(label(), "ハーネスのフォールバック  codex")

    try store.setGlobalFallbackPriority([gpt, opus], scope: .workspace(workspaceId))
    XCTAssertEqual(label(), "ハーネスのフォールバック  codex › claude", "外部の保存に追従する")

    try store.removeWorkspaceGlobalFallbackPriorityOverride(workspaceId: workspaceId)
    XCTAssertEqual(label(), "ハーネスのフォールバック  claude", "外部の上書き解除でグローバルの要約へ戻る")
    XCTAssertEqual(palette.render.rows[index].detail, "（継承）")

    try store.setGlobalFallbackPriority([opus, gpt], scope: .global)
    XCTAssertEqual(label(), "ハーネスのフォールバック  claude › codex")
  }

  /// workspace の上書きへ候補を追加するピッカーを開いている間に外部から上書きを解除されたら、ピッカーを閉じて
  /// 検索欄を空にし、一覧の `この workspace で上書き` へ焦点を戻す。
  func testExternalOverrideRemovalClosesAddPicker() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    try store.setGlobalFallbackPriority([opus], scope: .global)
    try store.setGlobalFallbackPriority([opus], scope: .workspace(workspaceId))
    let context = makeContext(store: store)
    wirePolicySignals(store, context)
    let palette = open(context: context, scope: .workspace)
    palette.render.selected = try row("候補を追加", in: palette)
    palette.render.onActivate()
    palette.render.query = "codex"
    palette.render.onQueryChange()
    XCTAssertEqual(palette.render.placeholder, pickerPlaceholder, "前提: ピッカーを開いている")
    let focusToken = palette.render.focusToken

    try store.removeWorkspaceGlobalFallbackPriorityOverride(workspaceId: workspaceId)
    XCTAssertTrue(waitUntil { palette.render.placeholder != pickerPlaceholder }, "ピッカーを閉じる")
    XCTAssertEqual(palette.render.query, "")
    XCTAssertFalse(palette.render.fieldVisible)
    XCTAssertGreaterThan(palette.render.focusToken, focusToken, "入力欄から一覧へ焦点を戻す")
    XCTAssertEqual(palette.render.rows[palette.render.selected].label, "この workspace で上書き")

    palette.render.onActivate()
    XCTAssertEqual(
      store.snapshot().fallback.workspaceChains[workspaceId], [opus], "戻った一覧の行がそのまま操作できる")
  }

  /// 候補の置換ピッカーを開いている間に外部から優先順が縮み、置換する位置が無くなったら、ピッカーを閉じて
  /// 検索欄を空にし、残った末尾の候補へ焦点を戻す。
  func testExternalChainShrinkClosesReplacePicker() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    try store.setGlobalFallbackPriority([opus, gpt], scope: .global)
    let context = makeContext(store: store)
    wirePolicySignals(store, context)
    let palette = open(context: context)
    palette.render.selected = try row("gpt-5.4 (codex)", in: palette)
    palette.render.onActivate()
    palette.render.query = "claude"
    palette.render.onQueryChange()
    XCTAssertEqual(palette.render.placeholder, pickerPlaceholder, "前提: 2 番目の候補の置換を開いている")
    let focusToken = palette.render.focusToken

    try store.setGlobalFallbackPriority([opus], scope: .global)
    XCTAssertTrue(waitUntil { palette.render.placeholder != pickerPlaceholder }, "ピッカーを閉じる")
    XCTAssertEqual(palette.render.query, "")
    XCTAssertFalse(palette.render.fieldVisible)
    XCTAssertGreaterThan(palette.render.focusToken, focusToken, "入力欄から一覧へ焦点を戻す")
    XCTAssertEqual(palette.render.rows[palette.render.selected].label, "claude-opus-4-6 (claude)")
    XCTAssertEqual(store.snapshot().fallback.globalChain, [opus], "外部の保存を上書きしない")
  }
}
