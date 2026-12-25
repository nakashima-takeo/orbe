import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension SettingsPaletteHarnessFallbackTests {
  private var pickerPlaceholder: String {
    L10n.string(.settingsHarnessFallbackPickerPlaceholder, .ja)
  }

  private func wirePolicySignals(_ store: HarnessConfigStore, _ context: HarnessSettingsContext) {
    _ = store.addChangeObserver { [signals = context.policySignals] _ in signals.bump() }
  }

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
