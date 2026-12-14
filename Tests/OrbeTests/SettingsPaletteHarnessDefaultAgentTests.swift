import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `harness-default-agent` の root 昇格・4 行サブパレット・スコープ継承と `⌫` 解除・
/// `default-agent` 初回 CLI 検出待ちからの独立・同一パレット内「合成プレビュー」ライブ連動を守る。
///
/// 壊れると何が起きるか: 未設定が「自動」と分からず `default-agent` の検出待ちに巻き込まれて操作不能になる、
/// workspace 上書きや `⌫` 解除・`←`/`Esc` 戻り選択復元が効かない、またはパレット内で既定 CLI を変更・解除しても
/// 「合成プレビュー」が古い初期タブのまま取り残される。
@MainActor
final class SettingsPaletteHarnessDefaultAgentTests: OrbeTestCase {
  private func makeContext(
    store: HarnessConfigStore,
    fallbackDefault: HarnessAgentKind? = nil
  ) throws -> HarnessSettingsContext {
    let repoDir = TestScratch.caseDir.appendingPathComponent(
      "default-agent-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(
      at: repoDir.appendingPathComponent(".git", isDirectory: true),
      withIntermediateDirectories: true)
    let target = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: repoDir.path))
    return HarnessSettingsContext(
      configStore: store,
      workspaceId: UUID(),
      workspaceName: "main",
      workspaceRootPath: repoDir.path,
      tabCwd: repoDir.path,
      repositoryTarget: target,
      effectiveHarnessDefaultAgent: fallbackDefault,
      userRoot: TestScratch.caseDir,
      scheduleDebounce: { _, _ in {} },
      copyToClipboard: { _ in }
    )
  }

  private func makePalette(
    scope: SettingsScope = .global,
    global: SettingsLayer = SettingsLayer(),
    override: SettingsLayer = SettingsLayer(),
    agents: [String] = ["claude", "codex", "agy"],
    hasResolvedCatalog: Bool = true,
    context: HarnessSettingsContext? = nil
  ) -> SettingsPaletteModel {
    SettingsPaletteModel(
      values: ScopedSettingsValues(scope: scope, global: global, override: override),
      fontNames: ["Menlo"],
      agents: agents,
      localization: LocalizationStore(language: .ja),
      hasResolvedCatalog: hasResolvedCatalog,
      harnessContext: context
    )
  }

  /// 未設定表示「自動」・`default-agent` 検出待ち非干渉・4 行構成と `●` 一致・
  /// global/workspace 確定と `⌫` 解除・絞り込み経由の `←`/`Esc` 選択復元を守る。
  func testRootSubpaletteScopesAndDetection() throws {
    let palette = makePalette(agents: [], hasResolvedCatalog: false)
    var applied: [(SettingChange, SettingsScope)] = []
    palette.onApply = { applied.append(($0, $1)) }
    let lastApplied: () -> (SettingChange, SettingsScope)? = { applied.last }

    let rowIdx = try XCTUnwrap(palette.rootRowIndex(for: .harnessDefaultAgent))
    XCTAssertTrue(palette.isDetectingAgent, "前提: default-agent は初回検出待ち")
    XCTAssertTrue(palette.render.rows[rowIdx].label.contains("自動"))

    // 検出待ち中でも 4 行サブパレットへ即潜り、global で codex を確定できる。
    palette.render.selected = rowIdx
    palette.render.onActivate()
    XCTAssertEqual(palette.render.breadcrumb, "‹ ハーネスの既定 CLI")
    XCTAssertEqual(
      palette.render.rows.map(\.label),
      ["● 自動（claude › codex › agy）", "  claude", "  codex", "  agy"])
    XCTAssertEqual(palette.render.selected, 0)

    palette.render.selected = 2
    palette.render.onActivate()
    XCTAssertEqual(lastApplied()?.0, SettingChange(SettingKeys.harnessDefaultAgent, "codex"))
    XCTAssertEqual(lastApplied()?.1, .global)
    XCTAssertEqual(palette.render.selected, rowIdx, "確定後は root の該当行へ復元")
    XCTAssertTrue(palette.render.rows[rowIdx].label.contains("codex"))

    // workspace スコープで継承ラベル確認 → agy 上書き → ⌫ 解除。
    verifyWorkspaceOverrideAndClear(palette: palette, rowIdx: rowIdx, lastApplied: lastApplied)

    // 絞り込み経由で潜り ← / Esc で戻るとクエリ消去＋該当行選択復元、先頭解除行で自動へ戻る。
    palette.render.selected = 0
    palette.render.onActivate()  // global へ戻す
    palette.render.query = "ハーネスの既定"
    palette.render.onQueryChange()
    palette.render.onActivate()
    palette.render.onLeft()
    XCTAssertEqual(palette.render.query, "")
    XCTAssertEqual(palette.render.selected, rowIdx)

    palette.render.onActivate()
    XCTAssertEqual(palette.render.selected, 2, "現設定 codex に初期選択")
    palette.render.onEscape()
    XCTAssertEqual(palette.render.selected, rowIdx)

    palette.render.onActivate()
    palette.render.selected = 0
    palette.render.onActivate()
    XCTAssertEqual(lastApplied()?.0, SettingChange(SettingKeys.harnessDefaultAgent, nil))
    XCTAssertEqual(lastApplied()?.1, .global)
    XCTAssertTrue(palette.render.rows[rowIdx].label.contains("自動"))
  }

  private func verifyWorkspaceOverrideAndClear(
    palette: SettingsPaletteModel,
    rowIdx: Int,
    lastApplied: () -> (SettingChange, SettingsScope)?
  ) {
    palette.render.selected = 0
    palette.render.onActivate()  // workspace スコープへ
    XCTAssertTrue(palette.render.rows[rowIdx].inherited)

    palette.render.selected = rowIdx
    palette.render.onActivate()
    XCTAssertEqual(
      palette.render.rows.map(\.label),
      ["  グローバルを継承（codex）", "  claude", "● codex", "  agy"])
    XCTAssertEqual(palette.render.selected, 2)

    palette.render.selected = 3
    palette.render.onActivate()
    XCTAssertEqual(lastApplied()?.0, SettingChange(SettingKeys.harnessDefaultAgent, "agy"))
    XCTAssertEqual(lastApplied()?.1, .workspace)
    XCTAssertFalse(palette.render.rows[rowIdx].inherited)
    XCTAssertTrue(palette.render.rows[rowIdx].label.contains("agy"))

    // global 表示ではアクティブ WS 上書き注記が出る。
    palette.render.selected = 0
    palette.render.onActivate()
    XCTAssertEqual(palette.render.rows[rowIdx].detail, "（この WS では agy）")
    palette.render.onActivate()  // workspace へ戻す

    // ⌫ で workspace 上書きを解除し継承表示へ戻す。
    palette.render.selected = rowIdx
    palette.render.onDelete()
    XCTAssertEqual(lastApplied()?.0, SettingChange(SettingKeys.harnessDefaultAgent, nil))
    XCTAssertEqual(lastApplied()?.1, .workspace)
    XCTAssertTrue(palette.render.rows[rowIdx].inherited)
    XCTAssertTrue(palette.render.rows[rowIdx].label.contains("codex"))
  }

  /// パレットを閉じずに `harness-default-agent` を変更・上書き・`nil` 解除してから
  /// 「合成プレビュー」を開くと、最新実効 CLI（未設定時はフォールバック）が初期タブに反映される。
  func testPromptPreviewTracksLiveDefaultAgent() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let ctx = try makeContext(store: store, fallbackDefault: .agy)
    let palette = makePalette(context: ctx)
    let rowIdx = try XCTUnwrap(palette.rootRowIndex(for: .harnessDefaultAgent))

    // 1. values 未設定時は context.effectiveHarnessDefaultAgent 互換フォールバックを使う。
    XCTAssertEqual(try openPreviewAgent(in: palette), .agy)

    // 2. パレットを閉じずに global を codex に変更 → 合成プレビューへ即反映。
    selectDefaultAgent(in: palette, rowIdx: rowIdx, optionIndex: 2)
    XCTAssertEqual(try openPreviewAgent(in: palette), .codex)

    // 3. workspace スコープで claude へ上書き → root を global に戻しても WS 実効値 claude が勝つ。
    palette.render.selected = 0
    palette.render.onActivate()  // workspace
    selectDefaultAgent(in: palette, rowIdx: rowIdx, optionIndex: 1)
    palette.render.selected = 0
    palette.render.onActivate()  // global に戻す
    XCTAssertEqual(try openPreviewAgent(in: palette), .claude)

    // 4. workspace 上書きを ⌫ 解除 → global 実効値 codex へ戻る。
    palette.render.selected = 0
    palette.render.onActivate()  // workspace
    palette.render.selected = rowIdx
    palette.render.onDelete()
    XCTAssertEqual(try openPreviewAgent(in: palette), .codex)

    // 5. 本番相当（fallbackDefault == nil）で global を自動解除 → 既定 .claude へ戻る。
    let prodCtx = try makeContext(store: store, fallbackDefault: nil)
    var global = SettingsLayer()
    global[SettingKeys.harnessDefaultAgent] = HarnessAgentKind.codex.rawValue
    let prodPalette = makePalette(global: global, context: prodCtx)
    let prodRowIdx = try XCTUnwrap(prodPalette.rootRowIndex(for: .harnessDefaultAgent))
    XCTAssertEqual(try openPreviewAgent(in: prodPalette), .codex)
    selectDefaultAgent(in: prodPalette, rowIdx: prodRowIdx, optionIndex: 0)
    XCTAssertEqual(try openPreviewAgent(in: prodPalette), .claude)
  }

  private func selectDefaultAgent(
    in palette: SettingsPaletteModel, rowIdx: Int, optionIndex: Int
  ) {
    palette.render.selected = rowIdx
    palette.render.onActivate()
    palette.render.selected = optionIndex
    palette.render.onActivate()
  }

  private func openPreviewAgent(in palette: SettingsPaletteModel) throws -> HarnessAgentKind {
    palette.openSubpalette(.harnessPromptPreview)
    let ctrl = try XCTUnwrap(
      palette.activeSubpalette as? HarnessPromptPreviewSubpaletteController)
    let agent = ctrl.previewModel.activeAgent
    palette.render.onLeft()
    return agent
  }
}
