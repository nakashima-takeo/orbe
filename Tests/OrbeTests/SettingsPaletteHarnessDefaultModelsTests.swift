import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 設定パレット「ハーネスの既定モデル」（root 集約行・2 段ドリル・単体/一括 `⌫` 解除・
/// 自由入力/検証・1 回スナップショット保持・未配線時偽スナップショット回避）を守るコア単体テスト。
@MainActor
final class SettingsPaletteHarnessDefaultModelsTests: OrbeTestCase {
  private func makeAvailableStatus(_ kind: HarnessAgentKind) -> HarnessAdapterStatus {
    HarnessAdapterStatus(
      kind: kind,
      customCommand: nil,
      managedState: .notInstalled,
      detectedPath: "/usr/bin/\(kind.pathExecutable)",
      nodeToolchain: HarnessNodeToolchain(node: "/usr/bin/node", npm: "/usr/bin/npm"),
      activeSource: .shellPATH(
        executable: "/usr/bin/\(kind.pathExecutable)", arguments: kind.pathArguments),
      updateState: nil,
      resolutionError: nil
    )
  }

  private func makeUnavailableStatus(_ kind: HarnessAgentKind) -> HarnessAdapterStatus {
    HarnessAdapterStatus(
      kind: kind,
      customCommand: nil,
      managedState: .notInstalled,
      detectedPath: nil,
      nodeToolchain: HarnessNodeToolchain(node: nil, npm: nil),
      activeSource: nil,
      updateState: nil,
      resolutionError: .adapterNotInstalled(kind)
    )
  }

  private func makeCatalog(
    settings: EffectiveSettings,
    claudeOptions: [HarnessModelCatalogOption] = [
      HarnessModelCatalogOption(
        value: "claude-opus-4-6", displayName: "Claude Opus 4.6", displayValue: "claude-opus-4-6"),
      HarnessModelCatalogOption(
        value: "claude-sonnet-4-5", displayName: "Claude Sonnet 4.5",
        displayValue: "claude-sonnet-4-5"),
    ],
    agyAvailable: Bool = false
  ) -> HarnessModelCatalogSnapshot {
    HarnessModelCatalog.build(
      settings: settings,
      adapterStatuses: [
        .claude: makeAvailableStatus(.claude),
        .codex: makeAvailableStatus(.codex),
        .agy: agyAvailable ? makeAvailableStatus(.agy) : makeUnavailableStatus(.agy),
      ],
      resolvedOptions: [
        .claude: HarnessModelCatalogResolvedOptions(source: .cached, options: claudeOptions),
        .codex: .empty,
        .agy: .empty,
      ]
    )
  }

  /// root 行の配置・要約・WS 上書き注記・継承・ラベル限定絞り込み・root `⌫` 一括解除を検証する。
  func testRootRowPlacementSummaryNotesFilterAndWorkspaceBulkClear() throws {
    var global = SettingsLayer()
    global[SettingKeys.harnessDefaultModelClaude] = "claude-sonnet-4-5"
    var override = SettingsLayer()
    override[SettingKeys.harnessDefaultModelCodex] = "gpt-5.4"

    let gl = SettingsPaletteModel(
      values: ScopedSettingsValues(scope: .global, global: global, override: override),
      fontNames: ["Menlo"], agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: .ja))
    let agentIdx = try XCTUnwrap(gl.rootRowIndex(for: .harnessDefaultAgent))
    let modelsIdx = try XCTUnwrap(gl.rootRowIndex(for: .harnessDefaultModels))
    XCTAssertEqual(modelsIdx, agentIdx + 1, "ハーネスの既定 CLI の直下に配置")
    XCTAssertTrue(gl.render.rows[modelsIdx].label.contains("カスタム（claude）"))
    XCTAssertEqual(gl.render.rows[modelsIdx].detail, "（この WS では codex を上書き）")

    // ラベル絞り込みは現在値文字列にヒットせずラベル本体のみで一致する。
    gl.render.query = "既定モデル"
    gl.render.onQueryChange()
    XCTAssertEqual(gl.render.rows.count, 2)
    XCTAssertTrue(gl.render.rows[1].label.contains("ハーネスの既定モデル"))
    gl.render.query = "claude-sonnet"
    gl.render.onQueryChange()
    XCTAssertEqual(gl.render.rows.count, 1)
    XCTAssertFalse(gl.render.rows[0].enabled)

    // workspace スコープの ⌫ で上書き中の全 CLI を一括解除する。
    let ws = SettingsPaletteModel(
      values: ScopedSettingsValues(scope: .workspace, global: global, override: override),
      fontNames: ["Menlo"], agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: .ja))
    var applied: [(SettingChange, SettingsScope)] = []
    ws.onApply = { applied.append(($0, $1)) }
    ws.render.selected = modelsIdx
    XCTAssertTrue(ws.render.rows[modelsIdx].label.contains("カスタム（claude, codex）"))
    XCTAssertFalse(ws.render.rows[modelsIdx].inherited)

    ws.render.onDelete()
    XCTAssertEqual(applied.map(\.0), [SettingChange(SettingKeys.harnessDefaultModelCodex, nil)])
    XCTAssertEqual(applied.map(\.1), [.workspace])
    XCTAssertTrue(ws.render.rows[modelsIdx].inherited)
    XCTAssertEqual(ws.render.rows[modelsIdx].detail, "（継承）")
  }

  /// 1 段目の 3 CLI 一覧・単体 `⌫` 解除・2 段目の候補選択確定・1 回スナップショット保持を検証する。
  func testTwoStageDrillSingleWorkspaceClearAndCachedSelection() throws {
    var snapshotCalls = 0
    var global = SettingsLayer()
    global[SettingKeys.harnessDefaultModelClaude] = "claude-opus-4-6"
    var override = SettingsLayer()
    override[SettingKeys.harnessDefaultModelCodex] = "gpt-5.4"

    let palette = SettingsPaletteModel(
      values: ScopedSettingsValues(scope: .workspace, global: global, override: override),
      fontNames: ["Menlo"], agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: .ja),
      harnessModelCatalog: { settings in
        snapshotCalls += 1
        return self.makeCatalog(settings: settings, agyAvailable: false)
      }
    )
    var applied: [(SettingChange, SettingsScope)] = []
    palette.onApply = { applied.append(($0, $1)) }

    let modelsIdx = try XCTUnwrap(palette.rootRowIndex(for: .harnessDefaultModels))
    palette.render.selected = modelsIdx
    palette.render.onActivate()
    XCTAssertEqual(snapshotCalls, 1)
    XCTAssertEqual(palette.render.breadcrumb, "‹ ハーネスの既定モデル")
    XCTAssertEqual(palette.render.headerPills.map(\.accent), [true])
    XCTAssertTrue(palette.render.rows[0].inherited)
    XCTAssertFalse(palette.render.rows[1].inherited)

    // 1 段目の ⌫ で codex のみ解除する。
    palette.render.selected = 1
    palette.render.onDelete()
    XCTAssertEqual(applied.last?.0, SettingChange(SettingKeys.harnessDefaultModelCodex, nil))
    XCTAssertTrue(palette.render.rows[1].inherited)
    XCTAssertEqual(palette.render.headerPills.map(\.accent), [false])

    // 2 段目 (claude): キャッシュ候補一覧・● 初期選択・←/→ 非離脱・候補確定で 1 段目へ復帰。
    palette.render.selected = 0
    XCTAssertTrue(palette.render.onRight())
    XCTAssertEqual(snapshotCalls, 1, "2 段目遷移でスナップショットを再取得しない")
    XCTAssertTrue(palette.render.fieldVisible && !palette.render.fieldIsFilter)
    XCTAssertEqual(palette.render.caption, "")
    XCTAssertEqual(
      palette.harnessDefaultModelPickerRows[palette.render.selected], .option("claude-opus-4-6"))
    palette.render.onLeft()
    XCTAssertFalse(palette.render.onRight())
    XCTAssertEqual(palette.render.breadcrumb, "‹ 既定モデル (claude)")

    palette.render.query = "sonnet"
    palette.render.onQueryChange()
    XCTAssertEqual(snapshotCalls, 1, "打鍵中にスナップショットを再取得しない")
    palette.render.onActivate()
    XCTAssertEqual(
      applied.last?.0, SettingChange(SettingKeys.harnessDefaultModelClaude, "claude-sonnet-4-5"))
    XCTAssertEqual(palette.render.breadcrumb, "‹ ハーネスの既定モデル")
    XCTAssertEqual(palette.render.selected, 0)

    palette.render.onLeft()
    XCTAssertNil(palette.harnessModelCatalogSnapshot)
    XCTAssertEqual(palette.render.selected, modelsIdx)
  }

  /// 2 段目の不正入力バナー・アダプタ利用不可案内・自由入力保存・未配線時 nil 保持を検証する。
  func testSecondStageValidationAdapterUnavailableNoticeAndUnwiredSafety() throws {
    let palette = SettingsPaletteModel(
      values: ScopedSettingsValues(scope: .global),
      fontNames: ["Menlo"], agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: .ja),
      harnessModelCatalog: { self.makeCatalog(settings: $0, agyAvailable: false) }
    )
    var applied: [SettingChange] = []
    palette.onApply = { change, _ in applied.append(change) }

    palette.drillIntoHarnessDefaultModels()
    palette.render.selected = 2  // agy（アダプタ利用不可・未キャッシュ）
    palette.render.onActivate()
    XCTAssertFalse(palette.render.caption.isEmpty, "利用不可 CLI では事前設定案内 caption を出す")
    XCTAssertEqual(palette.harnessDefaultModelPickerRows, [.reset, .info])

    palette.render.query = "bad\u{202E}id"
    palette.render.onQueryChange()
    XCTAssertEqual(palette.harnessDefaultModelPickerRows, [.banner])
    XCTAssertTrue(palette.render.rows[0].failure)
    palette.render.onActivate()
    XCTAssertTrue(applied.isEmpty, "不正入力時は Enter 無効")

    palette.render.query = "agy-custom-1"
    palette.render.onQueryChange()
    XCTAssertEqual(palette.harnessDefaultModelPickerRows, [.createCustom("agy-custom-1")])
    palette.render.onActivate()
    XCTAssertEqual(applied.last, SettingChange(SettingKeys.harnessDefaultModelAgy, "agy-custom-1"))
    XCTAssertEqual(palette.render.selected, 2)

    let unwired = SettingsPaletteModel(
      values: ScopedSettingsValues(scope: .global),
      fontNames: ["Menlo"], agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: .ja))
    unwired.drillIntoHarnessDefaultModels()
    XCTAssertNil(unwired.harnessModelCatalogSnapshot)
    unwired.render.onActivate()
    XCTAssertEqual(unwired.render.caption, "")
  }
}
