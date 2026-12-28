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
    try store.setGlobalFallbackPriority([opus])
    let palette = makePalette(context: makeContext(store: store))
    palette.startHarnessExtensionScan()
    let session = try XCTUnwrap(palette.harnessSession?.extensionSummary)
    XCTAssertTrue(waitUntil { !session.isScanning }, "前提: 初回集計による再描画を済ませておく")
    let index = try XCTUnwrap(palette.rootRowIndex(for: .subpalette(.harnessFallback)))
    XCTAssertEqual(palette.render.rows[index].detail, "claude")

    try store.setGlobalFallbackPriority([opus, gpt])
    XCTAssertEqual(palette.render.rows[index].detail, "claude › codex", "外部の保存に追従する")
    try store.setGlobalFallbackPriority([])
    XCTAssertEqual(
      palette.render.rows[index].detail, L10n.string(.settingsHarnessFallbackNone, .ja))
  }

  func testExternalChainShrinkClosesReplacePicker() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    try store.setGlobalFallbackPriority([opus, gpt])
    let context = makeContext(store: store)
    wirePolicySignals(store, context)
    let palette = open(context: context)
    palette.render.selected = try row("gpt-5.4 (codex)", in: palette)
    palette.render.onActivate()
    palette.render.query = "claude"
    palette.render.onQueryChange()
    XCTAssertEqual(palette.render.placeholder, pickerPlaceholder, "前提: 2 番目の候補の置換を開いている")
    let focusToken = palette.render.focusToken

    try store.setGlobalFallbackPriority([opus])
    XCTAssertTrue(waitUntil { palette.render.placeholder != pickerPlaceholder }, "ピッカーを閉じる")
    XCTAssertEqual(palette.render.query, "")
    XCTAssertFalse(palette.render.fieldVisible)
    XCTAssertGreaterThan(palette.render.focusToken, focusToken, "入力欄から一覧へ焦点を戻す")
    XCTAssertEqual(palette.render.rows[palette.render.selected].label, "claude-opus-4-6 (claude)")
    XCTAssertEqual(store.snapshot().fallback.globalChain, [opus], "外部の保存を上書きしない")
  }

  func testReplacePickerHandlesInputBeforeExternalRemovalIsRendered() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    try store.setGlobalFallbackPriority([opus, gpt])
    let context = makeContext(
      store: store,
      modelProbeStore: HarnessModelProbeStore(provider: StubHarnessModelProbeProvider()))
    wirePolicySignals(store, context)
    let palette = open(context: context)
    let render = palette.render
    render.selected = try row("gpt-5.4 (codex)", in: palette)
    render.onActivate()
    render.query = "agy gemini"
    render.onQueryChange()
    let gemini = HarnessFallbackCandidate(kind: .agy, model: "gemini", note: "調査")

    try store.setGlobalFallbackPriority([gemini])
    XCTAssertFalse(render.onRight(), "任意 ID を追加する行からは effort の一覧を開かない")
    render.onActivate()

    XCTAssertEqual(render.query, "")
    XCTAssertEqual(render.rows.firstIndex { $0.label == "gemini (agy)" }, render.selected)
    XCTAssertEqual(store.snapshot().globalFallbackPriority, [gemini])

    render.onActivate()
    XCTAssertTrue(render.fieldVisible)
    store.close()
    render.onEscape()
    XCTAssertFalse(render.fieldVisible)
    XCTAssertTrue(render.rows.contains { $0.failure }, "Esc で設定 DB のエラーを示す一覧に戻る")
  }
}
