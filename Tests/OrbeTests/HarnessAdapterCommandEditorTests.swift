import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessAdapterCommandEditorModel` と 3 段目カスタムコマンド編集の契約
/// （入場時スコープ選択・2 段 POSIX sh 検証・`global` 変更時の `workspace` 基準値追従と編集中下書き保護・
/// 空確定/`reset`・制御文字境界・下位解決プレビュー・root スコープ非混線書込・`Esc` 破棄）を守る。
///
/// 壊れると何が起きるか: workspace 上書きがあるのに global が開く、不正シェル構文が保存を素通りする、
/// global 変更で編集中の workspace 下書きが消える（または未編集の継承表示が古いまま残る）、
/// root スコープと混線して意図しない層へ書き込まれる、または未設定時の実フォールバック先と食い違う。
@MainActor
final class HarnessAdapterCommandEditorTests: OrbeTestCase {
  private typealias Support = HarnessAdapterTestSupport

  private func makeResolver(adaptersDir: URL, pathDir: URL) -> HarnessAdapterResolver {
    HarnessAdapterResolver(adaptersFolder: { adaptersDir }, pathProvider: { pathDir.path })
  }

  /// 入場時スコープ選択（workspace 上書き有無）・スコープ切替・インジケータ優先度・
  /// 2 段検証（同期字句／保存時 `/bin/sh -n`／必須引数警告なし・複合コマンド警告許可）・前後空白正規化を守る。
  func testInitialScopeAndTwoStageValidation() throws {
    let adaptersDir = TestScratch.caseDir.appendingPathComponent("ed-adp", isDirectory: true)
    let pathDir = TestScratch.caseDir.appendingPathComponent("ed-bin", isDirectory: true)
    try FileManager.default.createDirectory(at: adaptersDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: pathDir, withIntermediateDirectories: true)
    let resolver = makeResolver(adaptersDir: adaptersDir, pathDir: pathDir)

    let wsFirst = HarnessAdapterCommandEditorModel(
      kind: .codex, globalSaved: "g-cmd", workspaceSaved: "ws-cmd", adapterResolver: resolver,
      installingKinds: { [] })
    XCTAssertEqual(wsFirst.activeScope, .workspace, "workspace 上書きありなら .workspace 初期選択")
    XCTAssertEqual(wsFirst.indicator(for: .global), .saved)
    XCTAssertEqual(wsFirst.indicator(for: .workspace), .saved)

    let editor = HarnessAdapterCommandEditorModel(
      kind: .codex, globalSaved: nil, workspaceSaved: nil, adapterResolver: resolver,
      installingKinds: { [] })
    XCTAssertEqual(editor.activeScope, .global, "workspace 上書きなしなら .global 初期選択")

    var applied: [(SettingChange, SettingsScope)] = []
    editor.onApply = { applied.append(($0, $1)) }

    // 前後スペースのみの未変更確定は onApply せず正規化のみ。
    editor.currentDraft = "   "
    XCTAssertFalse(editor.isDirty(for: .global))
    editor.confirm()
    XCTAssertTrue(applied.isEmpty)

    // 第 1 段字句エラーは即座に表示され保存拒否。
    editor.currentDraft = "codex-acp 'unclosed"
    XCTAssertEqual(editor.displayedError, .unclosedSingleQuote)
    XCTAssertTrue(editor.displayedWarnings.isEmpty)
    XCTAssertEqual(editor.indicator(for: .global), .dirty)
    editor.confirm()
    XCTAssertTrue(applied.isEmpty)

    // 第 1 段通過・第 2 段 /bin/sh -n 失敗は confirm() で .shellSyntax 拒否。
    editor.currentDraft = "if true; then codex-acp"
    XCTAssertNil(editor.liveInspection?.error)
    editor.confirm()
    XCTAssertEqual(editor.displayedError, .shellSyntax)
    XCTAssertTrue(applied.isEmpty)

    // 複合コマンド警告のみ（対話エージェント必須引数警告は出さない）で保存許可。
    editor.currentDraft = "  direnv allow && codex-acp  "
    XCTAssertNil(editor.displayedError)
    XCTAssertEqual(editor.displayedWarnings, [.compoundCommand])
    editor.confirm()
    XCTAssertEqual(
      applied.last?.0,
      SettingChange(SettingKeys.harnessAdapterCommandCodex, "direnv allow && codex-acp"))
    XCTAssertEqual(applied.last?.1, .global)
    XCTAssertEqual(editor.feedback, .saved)
    XCTAssertEqual(editor.indicator(for: .global), .saved)

    // 非空保存済み値への前後 ASCII スペース付与は非 dirty 維持・onApply 非呼出・入力欄正規化＋syncRevision 更新。
    applied.removeAll()
    editor.currentDraft = "  direnv allow && codex-acp  "
    XCTAssertFalse(editor.isDirty(for: .global))
    XCTAssertEqual(editor.indicator(for: .global), .saved)
    let revBeforeNormalize = editor.syncRevision
    editor.confirm()
    XCTAssertTrue(applied.isEmpty, "前後 ASCII スペースのみの無変更確定は onApply を呼ばない")
    XCTAssertEqual(editor.currentDraft, "direnv allow && codex-acp", "確定で入力欄を基準値へ正規化する")
    XCTAssertNotEqual(editor.syncRevision, revBeforeNormalize, "正規化で syncRevision を進める")

    // 保存済み値の編集では .saved より .dirty が優先される。
    editor.currentDraft = "codex-acp --edited"
    XCTAssertEqual(editor.indicator(for: .global), .dirty, "保存済み編集時は dirty > saved")

    // Tab 切替で両スコープを往復でき、編集中の下書きが独立保持される。
    editor.cycleScope(forward: true)
    XCTAssertEqual(editor.activeScope, .workspace)
    editor.currentDraft = "ws-custom-codex"
    editor.cycleScope(forward: false)
    XCTAssertEqual(editor.activeScope, .global)
    XCTAssertEqual(editor.drafts[.workspace], "ws-custom-codex")
    XCTAssertEqual(editor.indicator(for: .workspace), .dirty)
  }

  /// `global` 保存・解除時に未上書き `workspace` の基準値を追従させ、
  /// 未編集なら下書きも追従・編集中なら下書きを保護し、保存済み `workspace` には干渉しない。
  func testGlobalChangeSyncsWsAndProtectsDraft() throws {
    let dir = TestScratch.caseDir.appendingPathComponent("sync-ws", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let resolver = makeResolver(adaptersDir: dir, pathDir: dir)

    // 1. workspace 未上書き・未編集: global 変更・解除で baseline / draft 双方追従。
    let clean = HarnessAdapterCommandEditorModel(
      kind: .claude, globalSaved: "old-global", workspaceSaved: nil, adapterResolver: resolver,
      installingKinds: { [] })
    clean.currentDraft = "new-global"
    clean.confirm()
    XCTAssertEqual(clean.baselines[.workspace], "new-global")
    XCTAssertEqual(clean.drafts[.workspace], "new-global")
    XCTAssertFalse(clean.isDirty(for: .workspace))

    clean.currentDraft = ""
    clean.confirm()
    XCTAssertEqual(clean.feedback, .clearedGlobal)
    XCTAssertEqual(clean.baselines[.workspace], "")
    XCTAssertEqual(clean.drafts[.workspace], "")

    // 2. workspace 未上書き・編集中: global 変更・解除で baseline のみ追従し編集中下書きを保護。
    let dirty = HarnessAdapterCommandEditorModel(
      kind: .claude, globalSaved: "old-global", workspaceSaved: nil, adapterResolver: resolver,
      installingKinds: { [] })
    dirty.selectScope(.workspace)
    dirty.currentDraft = "wip-ws-draft"
    XCTAssertTrue(dirty.isDirty(for: .workspace))

    dirty.selectScope(.global)
    dirty.currentDraft = "updated-global"
    dirty.confirm()
    XCTAssertEqual(dirty.baselines[.workspace], "updated-global")
    XCTAssertEqual(dirty.drafts[.workspace], "wip-ws-draft", "編集中の workspace 下書きを壊さない")
    XCTAssertTrue(dirty.isDirty(for: .workspace))

    dirty.currentDraft = ""
    dirty.confirm()
    XCTAssertEqual(dirty.baselines[.workspace], "")
    XCTAssertEqual(dirty.drafts[.workspace], "wip-ws-draft", "global 解除でも編集中下書きを保護")

    // 3. workspace 保存済み時は global 変更で workspace に干渉しない。
    let overridden = HarnessAdapterCommandEditorModel(
      kind: .claude, globalSaved: "g1", workspaceSaved: "ws1", adapterResolver: resolver,
      installingKinds: { [] })
    overridden.selectScope(.global)
    overridden.currentDraft = "g2"
    overridden.confirm()
    XCTAssertEqual(overridden.baselines[.workspace], "ws1")
    XCTAssertEqual(overridden.drafts[.workspace], "ws1")
  }

  /// 空確定・`reset()`・制御文字境界、および未設定時の実 `HarnessAdapterResolver` フォールバック解決プレビューを守る。
  func testEmptyResetAndFallbackPreview() throws {
    let adaptersDir = TestScratch.caseDir.appendingPathComponent("fb-adp", isDirectory: true)
    let pathDir = TestScratch.caseDir.appendingPathComponent("fb-bin", isDirectory: true)
    try FileManager.default.createDirectory(at: adaptersDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: pathDir, withIntermediateDirectories: true)
    let resolver = makeResolver(adaptersDir: adaptersDir, pathDir: pathDir)
    let ja = LocalizationStore(language: .ja)

    // 1. workspace 保存済みの空確定・未保存空確定 no-op・制御文字境界。
    let editor = HarnessAdapterCommandEditorModel(
      kind: .agy, globalSaved: "g-agy", workspaceSaved: "ws-agy", adapterResolver: resolver,
      installingKinds: { [] })
    var applied: [(SettingChange, SettingsScope)] = []
    editor.onApply = { applied.append(($0, $1)) }

    editor.currentDraft = "\n"
    XCTAssertFalse(editor.isDraftEmpty, "改行は空扱いしない")
    XCTAssertEqual(editor.displayedError, .controlCharacter)
    editor.confirm()
    XCTAssertTrue(applied.isEmpty)

    editor.currentDraft = "   "
    XCTAssertTrue(editor.isDraftEmpty)
    XCTAssertEqual(editor.previewCustomCommand, "g-agy", "空の間は継承先を表示")
    editor.confirm()
    XCTAssertEqual(applied.last?.0, SettingChange(SettingKeys.harnessAdapterCommandAgy, nil))
    XCTAssertEqual(applied.last?.1, .workspace)
    XCTAssertEqual(editor.feedback, .resetToInherited)
    XCTAssertEqual(editor.currentDraft, "g-agy")

    applied.removeAll()
    editor.currentDraft = ""
    editor.confirm()
    XCTAssertTrue(applied.isEmpty, "保存値なしでの空確定は onApply を呼ばない")
    XCTAssertEqual(editor.currentDraft, "g-agy")

    // 2. canReset（保存済み / dirty / 未保存 clean）と reset()（nil 適用・基準値復帰・focus 要求・clean 時 no-op）。
    try verifyCanResetAndResetBehavior(resolver: resolver)

    // 3. 下位解決プレビュー: 未導入 → PATH (agy acp) → 管理導入済み へ refreshFallbackStatus で追従。
    let plainEditor = HarnessAdapterCommandEditorModel(
      kind: .agy, globalSaved: nil, workspaceSaved: nil, adapterResolver: resolver,
      installingKinds: { [] })
    XCTAssertNil(plainEditor.previewCustomCommand)
    XCTAssertEqual(plainEditor.fallbackSummary(ja), "未導入")

    _ = try Support.makeExecutable(in: pathDir, name: "agy")
    plainEditor.refreshFallbackStatus()
    XCTAssertTrue(plainEditor.fallbackSummary(ja).contains("agy acp"))

    _ = try Support.seedManagedBinary(in: adaptersDir, seed: .init(kind: .agy, version: "1.2.3"))
    plainEditor.refreshFallbackStatus()
    XCTAssertTrue(plainEditor.fallbackSummary(ja).contains("1.2.3"))
  }

  private func verifyCanResetAndResetBehavior(resolver: HarnessAdapterResolver) throws {
    let editor = HarnessAdapterCommandEditorModel(
      kind: .agy, globalSaved: "g-agy", workspaceSaved: "ws-agy", adapterResolver: resolver,
      installingKinds: { [] })
    var applied: [(SettingChange, SettingsScope)] = []
    var focusCount = 0
    editor.onApply = { applied.append(($0, $1)) }
    editor.onRequestFocus = { focusCount += 1 }

    // 保存済み workspace で canReset == true → reset() で nil 適用・global 継承復帰・focus 発火。
    XCTAssertTrue(editor.canReset)
    editor.reset()
    XCTAssertEqual(applied.last?.0, SettingChange(SettingKeys.harnessAdapterCommandAgy, nil))
    XCTAssertEqual(applied.last?.1, .workspace)
    XCTAssertEqual(editor.feedback, .resetToInherited)
    XCTAssertEqual(editor.currentDraft, "g-agy")
    XCTAssertEqual(focusCount, 1)
    XCTAssertFalse(editor.canReset, "未保存かつ clean なら canReset == false")

    // clean 時の reset() は完全 no-op（onApply / onRequestFocus / syncRevision いずれも不変）。
    applied.removeAll()
    let cleanRev = editor.syncRevision
    editor.reset()
    XCTAssertTrue(applied.isEmpty)
    XCTAssertEqual(focusCount, 1, "clean 時の reset() は onRequestFocus を発火しない")
    XCTAssertEqual(editor.syncRevision, cleanRev)

    // 未保存 dirty 時は canReset == true → reset() は onApply せず基準値へ復帰し focus 発火。
    editor.currentDraft = "dirty-ws-agy"
    XCTAssertTrue(editor.canReset)
    editor.reset()
    XCTAssertTrue(applied.isEmpty, "未保存 dirty の reset() は onApply を呼ばない")
    XCTAssertEqual(editor.currentDraft, "g-agy")
    XCTAssertNil(editor.feedback)
    XCTAssertEqual(focusCount, 2)
    XCTAssertFalse(editor.canReset)

    // global 保存済みでの reset() は nil 適用・空復帰・focus 発火・未上書き workspace 基準値追従。
    editor.selectScope(.global)
    XCTAssertTrue(editor.canReset)
    editor.reset()
    XCTAssertEqual(applied.last?.0, SettingChange(SettingKeys.harnessAdapterCommandAgy, nil))
    XCTAssertEqual(applied.last?.1, .global)
    XCTAssertEqual(editor.feedback, .clearedGlobal)
    XCTAssertEqual(editor.currentDraft, "")
    XCTAssertEqual(editor.baselines[.workspace], "")
    XCTAssertEqual(focusCount, 4, "selectScope(+1) と reset(+1) で focus 要求")
    XCTAssertFalse(editor.canReset)
  }

  /// パレット 3 段目統合で root スコープと混線せず明示スコープへ書き込み、
  /// `segments` / `headerPills` 同期・`onBacktab()`・`onTapSegment`・`Esc` 破棄を守る。
  func testExplicitScopeApplyAndEscapeDiscard() throws {
    let (palette, store) = try makeCommandEditorPalette()
    defer { store.close() }
    var applied: [(SettingChange, SettingsScope)] = []
    palette.onApply = { applied.append(($0, $1)) }

    // root スコープは .global のまま、3 段目で .workspace へ明示保存し chrome（segments / headerPills）を追従させる。
    palette.openHarnessAdapters(focusing: .codex)
    let ctrl = try XCTUnwrap(palette.activeSubpalette as? HarnessAdaptersSubpaletteController)
    palette.render.selected = try XCTUnwrap(ctrl.detailRows.firstIndex(of: .editCustomCommand))
    XCTAssertTrue(palette.render.onRight())
    XCTAssertEqual(ctrl.page, .customCommand(.codex))
    XCTAssertEqual(palette.render.segments.map(\.active), [true, false])
    XCTAssertEqual(palette.render.segments.map(\.indicator), [.none, .none])
    XCTAssertEqual(palette.render.headerPills.map(\.accent), [false])

    XCTAssertTrue(palette.render.onTab(), "Tab で .workspace へ切替")
    XCTAssertEqual(palette.render.segments.map(\.active), [false, true])
    XCTAssertEqual(palette.render.headerPills.map(\.accent), [false], "未上書き WS は強調なし")
    ctrl.commandEditor?.currentDraft = "ws-codex-acp --stdio"
    XCTAssertEqual(palette.render.segments.map(\.indicator), [.none, .dirty])
    palette.render.onActivate()
    XCTAssertEqual(applied.last?.1, .workspace, "root スコープ .global に引きずられず .workspace へ保存")
    XCTAssertEqual(
      palette.values.override[SettingKeys.harnessAdapterCommand(for: .codex)],
      "ws-codex-acp --stdio")
    XCTAssertNil(palette.values.global[SettingKeys.harnessAdapterCommand(for: .codex)])
    XCTAssertEqual(palette.render.segments.map(\.indicator), [.none, .saved])
    XCTAssertEqual(palette.render.headerPills.map(\.accent), [true], "WS 上書き保存後はヘッダピル強調")

    // Shift+Tab・onTapSegment（範囲外含む）でスコープ切替と chrome 同期が守られる。
    XCTAssertTrue(palette.render.onBacktab(), "Shift+Tab で .global へ戻る")
    XCTAssertEqual(ctrl.commandEditor?.activeScope, .global)
    XCTAssertEqual(palette.render.segments.map(\.active), [true, false])
    XCTAssertEqual(palette.render.headerPills.map(\.accent), [false])
    palette.render.onTapSegment(-1)
    palette.render.onTapSegment(99)
    XCTAssertEqual(ctrl.commandEditor?.activeScope, .global, "範囲外セグメントタップは無視")
    palette.render.onTapSegment(1)
    XCTAssertEqual(ctrl.commandEditor?.activeScope, .workspace)
    XCTAssertEqual(palette.render.headerPills.map(\.accent), [true])

    // 未保存の下書きを編集して Esc → 破棄して詳細のカスタム編集行へ復帰。
    ctrl.commandEditor?.currentDraft = "unsaved-trash"
    XCTAssertEqual(palette.render.segments.map(\.indicator), [.none, .dirty])
    palette.render.onEscape()
    XCTAssertEqual(ctrl.page, .detail(.codex))
    XCTAssertNil(ctrl.commandEditor)
    XCTAssertEqual(
      palette.values.override[SettingKeys.harnessAdapterCommand(for: .codex)],
      "ws-codex-acp --stdio")
    XCTAssertEqual(
      palette.render.selected, ctrl.detailRows.firstIndex(of: .editCustomCommand),
      "Esc 復帰時は詳細のカスタムコマンド編集行へ選択復元")
  }

  private func makeCommandEditorPalette() throws -> (SettingsPaletteModel, HarnessConfigStore) {
    let store = HarnessConfigStore.open()
    let rootDir = TestScratch.caseDir.appendingPathComponent("cmd-int", isDirectory: true)
    let adaptersDir = rootDir.appendingPathComponent("adapters", isDirectory: true)
    let pathDir = rootDir.appendingPathComponent("bin", isDirectory: true)
    try FileManager.default.createDirectory(at: adaptersDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: pathDir, withIntermediateDirectories: true)
    let resolver = makeResolver(adaptersDir: adaptersDir, pathDir: pathDir)
    let manager = Support.makeTestAdapterManager(
      adaptersFolder: { adaptersDir }, pathProvider: { pathDir.path })
    let coord = HarnessAdapterCoordinator(manager: manager)
    let ctx = HarnessSettingsContext(
      configStore: store, workspaceId: UUID(), workspaceName: "main",
      repositoryTarget: nil,
      adapterResolver: resolver, adapterCoordinator: coord)
    let palette = SettingsPaletteModel(
      values: ScopedSettingsValues(scope: .global, global: SettingsLayer()),
      fontNames: ["Menlo"], agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: .ja), harnessContext: ctx)
    return (palette, store)
  }
}
