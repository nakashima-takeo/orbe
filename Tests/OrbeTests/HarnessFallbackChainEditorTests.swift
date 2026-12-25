import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class HarnessFallbackChainEditorTests: OrbeTestCase {
  private let workspaceId = UUID()
  private let opus = HarnessFallbackCandidate(kind: .claude, model: "claude-opus-4-6")
  private let gpt = HarnessFallbackCandidate(kind: .codex, model: "gpt-5.4")

  private struct Fixture {
    let editor: HarnessFallbackChainEditor
    let palette: SettingsPaletteModel
  }

  private func makeEditor(store: HarnessConfigStore, role: String) -> Fixture {
    let context = HarnessSettingsContext(
      configStore: store,
      workspaceId: workspaceId,
      workspaceName: "orbe-ws",
      repositoryTarget: nil,
      userRoot: TestScratch.caseDir.appendingPathComponent("chain-user", isDirectory: true),
      scheduleDebounce: { _, _ in {} },
      copyToClipboard: { _ in })
    let palette = SettingsPaletteModel(
      values: ScopedSettingsValues(scope: .global, override: SettingsLayer()),
      fontNames: ["Menlo"],
      agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: .ja),
      harnessContext: context,
      workspaceId: workspaceId)
    let editor = HarnessFallbackChainEditor(
      target: .role(role), context: context, host: palette.subpaletteHost,
      conditions: { EffectiveSettings(SettingsLayer()) })
    return Fixture(editor: editor, palette: palette)
  }

  private func add(_ query: String, with editor: HarnessFallbackChainEditor) throws {
    let picker = PaletteModel()
    editor.activate(.add)
    XCTAssertEqual(editor.pickerMode, .add)
    _ = editor.renderPicker(into: picker)
    picker.query = query
    editor.pickerQueryChanged()
    let index = try XCTUnwrap(editor.renderPicker(into: picker), "候補「\(query)」が選べる")
    editor.activatePicker(at: index)
    XCTAssertNil(editor.pickerMode, "確定でピッカーを閉じる")
  }

  private func labels(_ editor: HarnessFallbackChainEditor, store: HarnessConfigStore) -> [String] {
    editor.buildList(config: store.snapshot()).items.map(\.label)
  }

  func testRoleChainSavesPerRoleWithoutTouchingGlobalChain() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    try store.setRoleFallbackPriority([gpt], for: "writer", scope: .global)
    let fx = makeEditor(store: store, role: "reviewer")

    XCTAssertEqual(fx.editor.storedChain(in: store.snapshot()), [], "未設定の役割は空の優先順")
    XCTAssertTrue(
      labels(fx.editor, store: store).contains { $0.hasPrefix("全体のフォールバック順を継承") },
      "未設定の役割は全体順の継承を示す")

    try add("claude claude-opus-4-6", with: fx.editor)
    try add("codex gpt-5.4", with: fx.editor)
    let fallback = store.snapshot().fallback
    XCTAssertEqual(fallback.globalRoleChains["reviewer"], [opus, gpt])
    XCTAssertEqual(fallback.globalRoleChains["writer"], [gpt], "他の役割の優先順を変えない")
    XCTAssertEqual(fallback.globalChain, [], "全体の優先順を変えない")

    fx.editor.delete(.candidate(0))
    XCTAssertEqual(store.snapshot().fallback.globalRoleChains["reviewer"], [gpt])
  }

  func testWorkspaceOverrideCopiesGlobalRoleChainAndClearsOnlyItself() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    try store.setRoleFallbackPriority([opus], for: "reviewer", scope: .global)
    try store.setRoleFallbackPriority([gpt], for: "writer", scope: .workspace(workspaceId))
    let fx = makeEditor(store: store, role: "reviewer")
    fx.editor.scope = .workspace

    XCTAssertNil(fx.editor.storedChain(in: store.snapshot()), "上書き前は保存先がない")
    fx.editor.activate(.createOverride)
    XCTAssertEqual(
      store.snapshot().fallback.workspaceRoleChains[workspaceId]?["reviewer"], [opus],
      "上書きの作成でグローバル側の役割の優先順をコピーする")

    try add("codex gpt-5.4", with: fx.editor)
    XCTAssertEqual(
      store.snapshot().fallback.workspaceRoleChains[workspaceId]?["reviewer"], [opus, gpt])
    XCTAssertEqual(
      store.snapshot().fallback.globalRoleChains["reviewer"], [opus], "グローバル側は変えない")

    fx.editor.activate(.clearOverride)
    let fallback = store.snapshot().fallback
    XCTAssertNil(fallback.workspaceRoleChains[workspaceId]?["reviewer"])
    XCTAssertEqual(fallback.workspaceRoleChains[workspaceId]?["writer"], [gpt], "他の役割の上書きは残す")
    XCTAssertEqual(fallback.globalRoleChains["reviewer"], [opus])
  }
}
