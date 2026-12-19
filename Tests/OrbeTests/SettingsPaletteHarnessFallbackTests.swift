import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 設定パレット「ハーネスのフォールバック」——全体の優先順の追加・並べ替え・削除と workspace の上書き、切替条件
/// 2 項目の循環と上書き解除、設定 DB が使えないときに優先順だけを編集不可にする境界、root 検索での到達——を守る。
///
/// 壊れると何が起きるか: `⌥↑↓` / `⌫` が別の行や設定 DB に効かない、workspace の編集がグローバルの優先順を書き換える、
/// 設定 DB の故障で `settings.json` 側の切替条件まで変えられなくなる、root の検索で切替条件に辿り着けない。
@MainActor
final class SettingsPaletteHarnessFallbackTests: OrbeTestCase {
  private let workspaceId = UUID()
  private let opus = HarnessFallbackCandidate(kind: .claude, model: "claude-opus-4-6")
  private let gpt = HarnessFallbackCandidate(kind: .codex, model: "gpt-5.4")

  private func makeContext(store: HarnessConfigStore) -> HarnessSettingsContext {
    HarnessSettingsContext(
      configStore: store,
      workspaceId: workspaceId,
      workspaceName: "orbe-ws",
      workspaceRootPath: "",
      tabCwd: nil,
      repositoryTarget: nil,
      userRoot: TestScratch.caseDir.appendingPathComponent("fallback-user", isDirectory: true),
      scheduleDebounce: { _, _ in {} },
      copyToClipboard: { _ in })
  }

  private func open(
    context: HarnessSettingsContext?,
    scope: SettingsScope = .global,
    override: SettingsLayer = SettingsLayer()
  ) -> SettingsPaletteModel {
    let palette = SettingsPaletteModel(
      values: ScopedSettingsValues(scope: scope, override: override),
      fontNames: ["Menlo"],
      agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: .ja),
      harnessContext: context,
      workspaceId: workspaceId)
    palette.openHarnessFallback()
    return palette
  }

  private func row(
    _ label: String, in palette: SettingsPaletteModel,
    file: StaticString = #filePath, line: UInt = #line
  ) throws -> Int {
    try XCTUnwrap(
      palette.render.rows.firstIndex { $0.label.hasPrefix(label) }, "行「\(label)」が見つからない",
      file: file, line: line)
  }

  private func hasRow(_ label: String, in palette: SettingsPaletteModel) -> Bool {
    palette.render.rows.contains { $0.label.hasPrefix(label) }
  }

  private func addCandidate(_ query: String, in palette: SettingsPaletteModel) throws {
    palette.render.selected = try row("候補を追加", in: palette)
    palette.render.onActivate()
    palette.render.query = query
    palette.render.onQueryChange()
    palette.render.onActivate()
  }

  /// 追加は共通ピッカーから、並べ替えは `⌥↑↓`、削除は `⌫` で、どれも 1 操作ごとに設定 DB へ保存し選択が追従する。
  /// workspace スコープの編集は上書きを作ってからで、グローバルの優先順を変えない。
  func testPriorityEditsSaveImmediatelyAndWorkspaceOverrideKeepsGlobal() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let palette = open(context: makeContext(store: store))
    let global = { store.snapshot().fallback.globalChain }

    try addCandidate("claude claude-opus-4-6", in: palette)
    try addCandidate("codex gpt-5.4", in: palette)
    XCTAssertEqual(global(), [opus, gpt])
    XCTAssertEqual(palette.render.rows[palette.render.selected].label, "gpt-5.4 (codex)")

    XCTAssertEqual(palette.render.onOptionUp?(), true)
    XCTAssertEqual(global(), [gpt, opus])
    XCTAssertEqual(
      palette.render.rows[palette.render.selected].label, "gpt-5.4 (codex)", "選択が移動先へ追従する")
    _ = palette.render.onOptionUp?()
    XCTAssertEqual(global(), [gpt, opus], "先頭より上へは動かない")

    palette.render.selected = try row("claude-opus-4-6 (claude)", in: palette)
    palette.render.onDelete()
    XCTAssertEqual(global(), [gpt])

    XCTAssertTrue(palette.render.onTab(), "Tab で面全体のスコープを切り替える")
    XCTAssertEqual(palette.values.scope, .workspace)
    XCTAssertFalse(hasRow("候補を追加", in: palette), "未上書きの workspace は追加行を出さない")
    palette.render.selected = try row("この workspace で上書き", in: palette)
    palette.render.onActivate()
    XCTAssertEqual(store.snapshot().fallback.workspaceChains[workspaceId], [gpt], "上書きはグローバルのコピー")
    try addCandidate("claude claude-opus-4-6", in: palette)
    XCTAssertEqual(store.snapshot().fallback.workspaceChains[workspaceId], [gpt, opus])
    XCTAssertEqual(global(), [gpt], "workspace の編集はグローバルを変えない")
  }

  /// 切替条件は `Enter` / `→` で循環・反転して現在のスコープへ書き、workspace の上書きは `⌫` で解除する。
  func testConditionRowsCycleAndClearWorkspaceOverride() throws {
    let palette = open(context: nil, scope: .workspace)
    var applied: [(SettingChange, SettingsScope)] = []
    palette.onApply = { applied.append(($0, $1)) }

    palette.render.selected = try row("退避しきい値", in: palette)
    palette.render.onActivate()
    XCTAssertTrue(palette.render.onRight())
    XCTAssertEqual(palette.values.effHarnessFallbackThreshold, .percent90, "100% → 95% → 90% と循環する")
    XCTAssertTrue(palette.render.rows[palette.render.selected].label.hasPrefix("退避しきい値"))
    XCTAssertEqual(applied.map(\.1), [.workspace, .workspace])

    palette.render.selected = try row("従量課金枠", in: palette)
    palette.render.onActivate()
    XCTAssertEqual(palette.values.effHarnessFallbackOverage, .afterPlan)

    palette.render.selected = try row("退避しきい値", in: palette)
    palette.render.onDelete()
    XCTAssertFalse(palette.values.isOverriddenByWorkspace(.harnessFallbackThreshold))
    XCTAssertEqual(palette.values.effHarnessFallbackThreshold, .limitOnly, "解除でグローバルの値へ戻る")
    XCTAssertTrue(palette.values.isOverriddenByWorkspace(.harnessFallbackOverage))
  }

  /// 設定 DB が使えないときは優先順だけを失敗理由の行に置き換え、切替条件は編集できるまま残す。
  func testUnavailableDatabaseClosesOnlyPrioritySection() throws {
    let store = HarnessConfigStore.open()
    store.close()
    let palette = open(context: makeContext(store: store))
    var applied: [SettingChange] = []
    palette.onApply = { change, _ in applied.append(change) }

    XCTAssertTrue(palette.render.rows.contains { $0.failure }, "優先順の位置に失敗理由の行を出す")
    XCTAssertFalse(hasRow("候補を追加", in: palette))
    palette.render.selected = try row("退避しきい値", in: palette)
    palette.render.onActivate()
    XCTAssertEqual(palette.values.effHarnessFallbackThreshold, .percent95)
    XCTAssertEqual(applied.count, 1, "切替条件は設定 DB によらず書ける")
  }

  /// 優先順の面の `→` は候補の置換ピッカーと追加にだけ潜り、workspace の上書きの作成・解除は `Enter` だけで実行する。
  func testRightArrowDoesNotCreateOrClearWorkspaceOverride() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    try store.setGlobalFallbackPriority([opus], scope: .global)
    let palette = open(context: makeContext(store: store), scope: .workspace)
    let workspaceChain = { store.snapshot().fallback.workspaceChains[self.workspaceId] }

    palette.render.selected = try row("この workspace で上書き", in: palette)
    XCTAssertFalse(palette.render.onRight())
    XCTAssertNil(workspaceChain(), "→ では上書きを作らない")
    palette.render.onActivate()
    XCTAssertEqual(workspaceChain(), [opus])

    palette.render.selected = try row("グローバルを継承に戻す", in: palette)
    XCTAssertFalse(palette.render.onRight())
    XCTAssertEqual(workspaceChain(), [opus], "→ では上書きを解除しない")
    palette.render.onActivate()
    XCTAssertNil(workspaceChain())
  }

  /// root の集約行は編集中スコープの実効優先順を要約する。global では workspace の上書き（優先順・切替条件）に注記を
  /// 添えて `⌫` を効かせず、workspace では `⌫` 1 回で優先順と切替条件の上書きをまとめて解除して継承表示へ戻す。
  func testRootRowSummarizesNotesAndClearsWorkspaceOverridesAtOnce() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    try store.setGlobalFallbackPriority([opus], scope: .global)
    try store.setGlobalFallbackPriority([gpt, opus], scope: .workspace(workspaceId))
    var override = SettingsLayer()
    override[SettingKeys.harnessFallbackThreshold] = .percent90
    func root(_ scope: SettingsScope) -> SettingsPaletteModel {
      SettingsPaletteModel(
        values: ScopedSettingsValues(scope: scope, override: override), fontNames: ["Menlo"],
        agents: ["claude", "codex", "agy"], localization: LocalizationStore(language: .ja),
        harnessContext: makeContext(store: store), workspaceId: workspaceId)
    }
    let workspaceChain = { store.snapshot().fallback.workspaceChains[self.workspaceId] }

    let global = root(.global)
    let globalIndex = try XCTUnwrap(global.rootRowIndex(for: .harnessFallback))
    XCTAssertEqual(global.render.rows[globalIndex].label, "ハーネスのフォールバック  claude")
    XCTAssertEqual(global.render.rows[globalIndex].detail, "（この WS で上書き）")
    XCTAssertFalse(global.render.rows[globalIndex].inherited)
    global.render.selected = globalIndex
    global.render.onDelete()
    XCTAssertEqual(workspaceChain(), [gpt, opus], "global スコープの ⌫ は何も解除しない")
    XCTAssertTrue(global.values.isOverriddenByWorkspace(.harnessFallbackThreshold))

    let workspace = root(.workspace)
    var applied: [SettingChange] = []
    workspace.onApply = { change, _ in applied.append(change) }
    let index = try XCTUnwrap(workspace.rootRowIndex(for: .harnessFallback))
    XCTAssertEqual(workspace.render.rows[index].label, "ハーネスのフォールバック  codex › claude")
    XCTAssertFalse(workspace.render.rows[index].inherited)
    XCTAssertNil(workspace.render.rows[index].detail)
    workspace.render.selected = index
    workspace.render.onDelete()
    XCTAssertNil(workspaceChain(), "優先順の上書きを解除する")
    XCTAssertFalse(workspace.values.isOverriddenByWorkspace(.harnessFallbackThreshold))
    XCTAssertEqual(applied.count, 1, "切替条件の上書きも同じ ⌫ で解除する")
    XCTAssertEqual(workspace.render.rows[index].label, "ハーネスのフォールバック  claude")
    XCTAssertTrue(workspace.render.rows[index].inherited)
    XCTAssertEqual(workspace.render.rows[index].detail, "（継承）")

    workspace.render.selected = index
    workspace.render.onDelete()
    XCTAssertEqual(applied.count, 1, "上書きが無ければ 2 回目の ⌫ は何もしない")
    XCTAssertEqual(store.snapshot().fallback.globalChain, [opus], "グローバルの優先順は変えない")
  }

  /// root の検索は面の名前に加えて切替条件 2 項目のラベルでも集約行に当たり、Enter でその面へ入る。
  func testRootSearchFindsFallbackRowByConditionLabels() throws {
    for query in ["フォールバック", "退避しきい値", "従量課金枠"] {
      let palette = SettingsPaletteModel(
        values: ScopedSettingsValues(), fontNames: ["Menlo"], agents: ["claude", "codex", "agy"],
        localization: LocalizationStore(language: .ja))
      palette.render.query = query
      palette.render.onQueryChange()
      XCTAssertTrue(
        palette.render.rows.contains { $0.label.hasPrefix("ハーネスのフォールバック") },
        "「\(query)」で集約行に当たる")
      palette.render.selected = try row("ハーネスのフォールバック", in: palette)
      palette.render.onActivate()
      XCTAssertTrue(palette.activeSubpalette is HarnessFallbackSubpaletteController)
    }
  }
}
