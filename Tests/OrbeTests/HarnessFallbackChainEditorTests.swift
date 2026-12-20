import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessFallbackChainEditor` の役割対象（`.role(String)`）——役割の優先順の保存先、未上書き時の継承表示、
/// workspace 上書きの作成と解除、ピッカーからの追加・削除——を守る。
///
/// 壊れると何が起きるか: 役割の優先順の編集が全体の優先順を書き換える、workspace の上書きがグローバル側の
/// 役割の優先順をコピーせずに作られる、上書きの解除で別の役割やグローバル側まで消える。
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
      workspaceRootPath: "",
      tabCwd: nil,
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

  /// ピッカーで `query` に一致する最初の候補を確定する。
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

  /// グローバルの役割の優先順は役割ごとに保存され、全体の優先順と他の役割の優先順を変えない。
  /// 未設定の間は全体順の継承として表示する。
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

  /// workspace スコープでは上書きを作るまで保存先がなく、作成時はグローバル側の役割の優先順をコピーする。
  /// 解除はこの workspace のこの役割だけを消す。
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
