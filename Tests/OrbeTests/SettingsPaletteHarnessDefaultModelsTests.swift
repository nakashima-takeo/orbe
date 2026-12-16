import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 設定パレット「ハーネスの既定モデル」（root 集約行・2 段ドリル・単体/一括 `⌫` 解除・
/// スコープピルと WS 上書き注記・解除行とカスタム指定・自由入力検証・`Esc` 破棄・
/// 1 回スナップショット保持・未配線時 `nil` 安全）を守る。
///
/// 壊れると何が起きるか: root の要約や WS 上書き注記・`⌫` 解除が壊れて現在効いている既定モデルが
/// 判別できなくなる、2 段目での自由入力検証・前後空白 trim・`Esc` 破棄復帰が壊れる、
/// 打鍵ごとに 3 CLI のアダプタ走査が走って入力が重くなる、または未配線環境で偽の未導入案内が出る。
@MainActor
final class SettingsPaletteHarnessDefaultModelsTests: OrbeTestCase {
  private func makeAvailableStatus(_ kind: HarnessAgentKind) -> HarnessAdapterStatus {
    HarnessAdapterStatus(
      kind: kind, customCommand: nil, managedState: .notInstalled,
      detectedPath: "/usr/bin/\(kind.pathExecutable)",
      nodeToolchain: HarnessNodeToolchain(node: "/usr/bin/node", npm: "/usr/bin/npm"),
      activeSource: .shellPATH(
        executable: "/usr/bin/\(kind.pathExecutable)", arguments: kind.pathArguments),
      updateState: nil, resolutionError: nil)
  }

  private func makeUnavailableStatus(_ kind: HarnessAgentKind) -> HarnessAdapterStatus {
    HarnessAdapterStatus(
      kind: kind, customCommand: nil, managedState: .notInstalled, detectedPath: nil,
      nodeToolchain: HarnessNodeToolchain(node: nil, npm: nil), activeSource: nil,
      updateState: nil, resolutionError: .adapterNotInstalled(kind))
  }

  private func makeCatalog(
    settings: EffectiveSettings,
    claudeOptions: [HarnessModelCatalogOption] = [
      HarnessModelCatalogOption(
        value: "claude-opus-4-6", displayName: "Claude Opus 4.6", displayValue: "claude-opus-4-6"),
      HarnessModelCatalogOption(
        value: "claude-sonnet-4-5", displayName: "Claude Sonnet 4.5",
        displayValue: "claude-sonnet-4-5"),
      HarnessModelCatalogOption(
        value: "sonnet-fast", displayName: "Sonnet Fast", displayValue: "sonnet-fast"),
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
      ])
  }

  /// root 行の配置・未設定/カスタム要約・WS 上書き注記・継承・ラベル限定絞り込み＆絞り込み経由の
  /// 潜り/戻り選択復元・global `⌫` 無効・WS `⌫` 一括解除を検証する。
  func testRootRowPlacementSummaryNotesFilterAndWorkspaceBulkClear() throws {
    let emptyRoot = SettingsPaletteModel(
      values: ScopedSettingsValues(scope: .global),
      fontNames: ["Menlo"], agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: .ja))
    let modelsIdx = try XCTUnwrap(emptyRoot.rootRowIndex(for: .harnessDefaultModels))
    XCTAssertEqual(
      modelsIdx, try XCTUnwrap(emptyRoot.rootRowIndex(for: .harnessDefaultAgent)) + 1,
      "ハーネスの既定 CLI の直下に配置")
    XCTAssertTrue(emptyRoot.render.rows[modelsIdx].label.contains("CLI 既定"))

    var global = SettingsLayer()
    global[SettingKeys.harnessDefaultModelClaude] = "claude-sonnet-4-5"
    var override = SettingsLayer()
    override[SettingKeys.harnessDefaultModelCodex] = "gpt-5.4"

    let gl = SettingsPaletteModel(
      values: ScopedSettingsValues(scope: .global, global: global, override: override),
      fontNames: ["Menlo"], agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: .ja))
    var globalApplied: [SettingChange] = []
    gl.onApply = { change, _ in globalApplied.append(change) }
    XCTAssertTrue(gl.render.rows[modelsIdx].label.contains("カスタム（claude）"))
    XCTAssertEqual(gl.render.rows[modelsIdx].detail, "（この WS では codex を上書き）")
    gl.render.selected = modelsIdx
    gl.render.onDelete()
    XCTAssertTrue(globalApplied.isEmpty, "global スコープの root ⌫ は何もしない")

    // ラベル限定絞り込み（現在値文字列ではヒットしない）と、絞り込み経由の潜り→Esc 戻りの選択復元。
    gl.render.query = "claude-sonnet"
    gl.render.onQueryChange()
    XCTAssertEqual(gl.render.rows.count, 1)
    XCTAssertFalse(gl.render.rows[0].enabled)

    gl.render.query = "既定モデル"
    gl.render.onQueryChange()
    XCTAssertEqual(gl.render.rows.count, 2)
    gl.render.onActivate()
    XCTAssertEqual(gl.render.breadcrumb, "‹ ハーネスの既定モデル")
    gl.render.onEscape()
    XCTAssertEqual(gl.render.query, "")
    XCTAssertEqual(gl.render.selected, modelsIdx, "絞り込み経由の戻りで元行へ復元")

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

  /// 1 段目の global 個別 WS 上書き注記・単体 `⌫` 解除・2 段目のスコープピル 3 態と解除行ラベル・
  /// `.reset` 確定・`Esc` 破棄復元・1 回スナップショット保持を検証する。
  func testTwoStageDrillScopePillsSingleClearResetAndEscape() throws {
    var snapshotCalls = 0
    var global = SettingsLayer()
    global[SettingKeys.harnessDefaultModelClaude] = "claude-opus-4-6"
    var override = SettingsLayer()
    override[SettingKeys.harnessDefaultModelCodex] = "gpt-5.4"

    // 1. global 1 段目: アクティブ WS 上書き中の codex に個別注記が付き、global の ⌫ は無反応。
    let gl = SettingsPaletteModel(
      values: ScopedSettingsValues(scope: .global, global: global, override: override),
      fontNames: ["Menlo"], agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: .ja),
      harnessModelCatalog: { self.makeCatalog(settings: $0) })
    var glApplied: [SettingChange] = []
    gl.onApply = { change, _ in glApplied.append(change) }
    gl.drillIntoHarnessDefaultModels()
    XCTAssertEqual(gl.render.headerPills.map(\.label), ["グローバル"])
    XCTAssertEqual(gl.render.headerPills.map(\.accent), [false])
    XCTAssertEqual(gl.render.rows[1].detail, "（この WS では gpt-5.4）")
    gl.render.selected = 1
    gl.render.onDelete()
    XCTAssertTrue(glApplied.isEmpty, "global 1 段目の ⌫ は何もしない")
    gl.render.selected = 0
    gl.render.onActivate()
    XCTAssertEqual(gl.render.rows[0].label, "  CLI 既定（未指定）")
    gl.render.selected = 0
    gl.render.onActivate()
    XCTAssertEqual(glApplied.last, SettingChange(SettingKeys.harnessDefaultModelClaude, nil))
    XCTAssertEqual(gl.render.selected, 0)

    // 2. workspace 1 段目・2 段目: 単体 ⌫・未上書き ⌫ no-op・2 段目スコープピル・継承解除・Esc 破棄。
    let ws = SettingsPaletteModel(
      values: ScopedSettingsValues(scope: .workspace, global: global, override: override),
      fontNames: ["Menlo"], agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: .ja),
      harnessModelCatalog: { settings in
        snapshotCalls += 1
        return self.makeCatalog(settings: settings, agyAvailable: false)
      })
    try verifyWorkspaceTwoStageFlow(ws: ws, snapshotCalls: { snapshotCalls })
  }

  /// 2 段目の現在カスタム指定初期選択・前方一致優先フィルタ・前後空白 trim 保存・
  /// クエリ空戻し選択復帰・256 超／禁止文字エラー出し分け・利用不可案内・未配線 `nil` 安全を検証する。
  func testSecondStageCustomSelectionQueryFilterValidationAndUnwiredSafety() throws {
    var global = SettingsLayer()
    global[SettingKeys.harnessDefaultModelClaude] = "claude-custom-current"
    let palette = SettingsPaletteModel(
      values: ScopedSettingsValues(scope: .global, global: global),
      fontNames: ["Menlo"], agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: .ja),
      harnessModelCatalog: { self.makeCatalog(settings: $0, agyAvailable: false) })
    var applied: [SettingChange] = []
    palette.onApply = { change, _ in applied.append(change) }

    palette.drillIntoHarnessDefaultModels()
    palette.render.selected = 0  // claude（候補外の現在カスタム指定あり）
    palette.render.onActivate()
    XCTAssertEqual(
      palette.harnessDefaultModelPickerRows[palette.render.selected],
      .currentCustom("claude-custom-current"),
      "候補外の現在カスタム指定へ初期選択が着地する")

    // 前方一致（sonnet-fast）が部分一致（claude-sonnet-4-5）より先に並び、空戻しで現在行へ復帰する。
    palette.render.query = "son"
    palette.render.onQueryChange()
    XCTAssertEqual(
      palette.harnessDefaultModelPickerRows,
      [.option("sonnet-fast"), .option("claude-sonnet-4-5"), .createCustom("son")])
    XCTAssertEqual(palette.render.selected, 0, "非空クエリ時は先頭有効行へ着地")
    palette.render.query = ""
    palette.render.onQueryChange()
    XCTAssertEqual(
      palette.harnessDefaultModelPickerRows[palette.render.selected],
      .currentCustom("claude-custom-current"),
      "クエリ空戻しで currentRowIndex へ復帰する")

    // 完全一致入力では重複 .createCustom を出さず、現在カスタム行の Enter でそのまま保存復帰できる。
    palette.render.query = "claude-opus-4-6"
    palette.render.onQueryChange()
    XCTAssertEqual(palette.harnessDefaultModelPickerRows, [.option("claude-opus-4-6")])
    palette.render.query = ""
    palette.render.onQueryChange()
    palette.render.onActivate()
    XCTAssertEqual(
      applied.last, SettingChange(SettingKeys.harnessDefaultModelClaude, "claude-custom-current"))

    try verifyValidationAdapterCaptionAndUnwired(palette: palette, applied: { applied })
  }

  private func verifyWorkspaceTwoStageFlow(
    ws: SettingsPaletteModel, snapshotCalls: () -> Int
  ) throws {
    var applied: [(SettingChange, SettingsScope)] = []
    ws.onApply = { applied.append(($0, $1)) }
    let modelsIdx = try XCTUnwrap(ws.rootRowIndex(for: .harnessDefaultModels))
    ws.render.selected = modelsIdx
    ws.render.onActivate()
    XCTAssertEqual(snapshotCalls(), 1)
    XCTAssertEqual(ws.render.headerPills.map(\.accent), [true])

    // 未上書き行（claude）の ⌫ は no-op、上書き行（codex）の ⌫ は単体解除。
    ws.render.selected = 0
    ws.render.onDelete()
    XCTAssertTrue(applied.isEmpty, "未上書き行の ⌫ は何もしない")
    ws.render.selected = 1
    ws.render.onDelete()
    XCTAssertEqual(applied.last?.0, SettingChange(SettingKeys.harnessDefaultModelCodex, nil))
    XCTAssertTrue(ws.render.rows[1].inherited)
    XCTAssertEqual(ws.render.headerPills.map(\.accent), [false])

    // 2 段目 (claude): 未上書きピル → 継承解除行ラベル → Esc 破棄 → 候補確定 → 上書きピル → .reset 解除。
    ws.render.selected = 0
    XCTAssertTrue(ws.render.onRight())
    XCTAssertEqual(snapshotCalls(), 1, "2 段目遷移でスナップショットを再取得しない")
    XCTAssertTrue(ws.render.fieldVisible && !ws.render.fieldIsFilter)
    XCTAssertEqual(ws.render.headerPills.map(\.label), ["この workspace"])
    XCTAssertEqual(ws.render.headerPills.map(\.accent), [false])
    XCTAssertEqual(ws.render.rows[0].label, "  グローバルを継承（claude-opus-4-6）")
    XCTAssertEqual(
      ws.harnessDefaultModelPickerRows[ws.render.selected], .option("claude-opus-4-6"))
    ws.render.onLeft()
    XCTAssertFalse(ws.render.onRight())
    XCTAssertEqual(ws.render.breadcrumb, "‹ claude")

    ws.render.query = "unsaved-query"
    ws.render.onQueryChange()
    XCTAssertEqual(snapshotCalls(), 1, "打鍵中にスナップショットを再取得しない")
    let beforeEscCount = applied.count
    ws.render.onEscape()
    XCTAssertEqual(applied.count, beforeEscCount, "Esc は変更を破棄する")
    XCTAssertEqual(ws.render.query, "")
    XCTAssertEqual(ws.render.breadcrumb, "‹ ハーネスの既定モデル")
    XCTAssertEqual(ws.render.selected, 0)

    ws.render.onActivate()
    ws.render.query = "claude-sonnet"
    ws.render.onQueryChange()
    ws.render.onActivate()
    XCTAssertEqual(
      applied.last?.0, SettingChange(SettingKeys.harnessDefaultModelClaude, "claude-sonnet-4-5"))

    ws.render.onActivate()
    XCTAssertEqual(ws.render.headerPills.map(\.label), ["この workspace · 上書き"])
    XCTAssertEqual(ws.render.headerPills.map(\.accent), [true])
    ws.render.selected = 0  // .reset（グローバル継承へ戻す）
    ws.render.onActivate()
    XCTAssertEqual(applied.last?.0, SettingChange(SettingKeys.harnessDefaultModelClaude, nil))
    XCTAssertTrue(ws.render.rows[0].inherited)

    ws.render.onLeft()
    XCTAssertNil(ws.harnessModelCatalogSnapshot)
    XCTAssertEqual(ws.render.selected, modelsIdx)
  }

  private func verifyValidationAdapterCaptionAndUnwired(
    palette: SettingsPaletteModel, applied: () -> [SettingChange]
  ) throws {
    let l10n = LocalizationStore(language: .ja)
    palette.render.selected = 2  // agy（アダプタ利用不可・未キャッシュ）
    palette.render.onActivate()
    XCTAssertFalse(palette.render.caption.isEmpty, "利用不可 CLI では事前設定案内 caption を出す")
    XCTAssertEqual(palette.harnessDefaultModelPickerRows, [.reset, .info])

    let beforeCount = applied().count
    palette.render.selected = 1  // .info
    palette.render.onActivate()
    XCTAssertEqual(applied().count, beforeCount, ".info 行で Enter は無反応")

    palette.render.query = String(repeating: "a", count: 257)
    palette.render.onQueryChange()
    XCTAssertEqual(palette.harnessDefaultModelPickerRows, [.banner])
    XCTAssertEqual(palette.render.rows[0].label, l10n.string(.settingsHarnessModelErrTooLong))
    palette.render.onActivate()
    XCTAssertEqual(applied().count, beforeCount)

    palette.render.query = "bad\u{202E}id"
    palette.render.onQueryChange()
    XCTAssertEqual(palette.harnessDefaultModelPickerRows, [.banner])
    XCTAssertEqual(palette.render.rows[0].label, l10n.string(.settingsHarnessModelErrForbidden))
    palette.render.onActivate()
    XCTAssertEqual(applied().count, beforeCount)

    // 前後空白は trim してから保存する。
    palette.render.query = "  agy-custom-1  "
    palette.render.onQueryChange()
    XCTAssertEqual(palette.harnessDefaultModelPickerRows, [.createCustom("agy-custom-1")])
    palette.render.onActivate()
    XCTAssertEqual(
      applied().last, SettingChange(SettingKeys.harnessDefaultModelAgy, "agy-custom-1"))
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
