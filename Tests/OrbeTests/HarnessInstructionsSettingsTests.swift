import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 設定パレット「ローカル指示」サブパレット（`HarnessInstructionsEditorModel` とコントローラ）の
/// 3 層切替・デバウンス自動保存・空削除・クリア・1 MiB/NUL/DB 不在エラー・離脱/破棄フラッシュを守る。
///
/// 壊れると何が起きるか: タブ切替や離脱で書きかけの指示が消える、連続編集で古い予約が最新値を上書きする、
/// 非 git フォルダで編集欄が出て保存エラーになる、1 MiB 超過や NUL 混入が検証を素通りして DB を壊す、
/// または `deinit` 後に孤児デバウンスが発火する。
private struct DebounceEntry {
  let id: Int
  var cancelled: Bool
  let action: @MainActor () -> Void
}

@MainActor
final class HarnessInstructionsSettingsTests: OrbeTestCase {
  final class DebounceQueue {
    private(set) var scheduledDelays: [TimeInterval] = []
    private(set) var activeCount = 0
    private var entries: [DebounceEntry] = []
    private var nextId = 0

    func schedule(delay: TimeInterval, action: @escaping @MainActor () -> Void) -> () -> Void {
      let id = nextId
      nextId += 1
      scheduledDelays.append(delay)
      activeCount += 1
      entries.append(DebounceEntry(id: id, cancelled: false, action: action))
      return { [weak self] in
        guard let self, let idx = self.entries.firstIndex(where: { $0.id == id }),
          !self.entries[idx].cancelled
        else { return }
        self.entries[idx].cancelled = true
        self.activeCount -= 1
      }
    }

    @MainActor
    func fireAllPending() {
      let snapshot = entries
      for entry in snapshot where !entry.cancelled {
        if let idx = entries.firstIndex(where: { $0.id == entry.id }), !entries[idx].cancelled {
          entries[idx].cancelled = true
          activeCount -= 1
          entry.action()
        }
      }
    }
  }

  func makeDirectory(_ name: String, git: Bool) throws -> URL {
    let dir = TestScratch.caseDir.appendingPathComponent(
      "\(name)-\(UUID().uuidString)", isDirectory: true)
    if git {
      try FileManager.default.createDirectory(
        at: dir.appendingPathComponent(".git", isDirectory: true),
        withIntermediateDirectories: true)
    } else {
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    return dir
  }

  func makeContext(
    store: HarnessConfigStore,
    dir: URL?,
    workspaceId: UUID = UUID(),
    debounce: DebounceQueue = DebounceQueue()
  ) -> HarnessSettingsContext {
    let target = dir.flatMap { HarnessRepositoryTarget.resolve(path: $0.path) }
    return HarnessSettingsContext(
      configStore: store,
      workspaceId: workspaceId,
      workspaceName: "main-ws",
      workspaceRootPath: dir?.path ?? "/nonexistent/orbe-missing",
      tabCwd: dir?.path,
      repositoryTarget: target,
      effectiveHarnessDefaultAgent: .claude,
      userRoot: TestScratch.caseDir,
      scheduleDebounce: { delay, action in debounce.schedule(delay: delay, action: action) },
      copyToClipboard: { _ in }
    )
  }

  func makePalette(context: HarnessSettingsContext) -> SettingsPaletteModel {
    SettingsPaletteModel(
      values: ScopedSettingsValues(scope: .global, global: SettingsLayer()),
      fontNames: ["Menlo"],
      agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: .ja),
      harnessContext: context
    )
  }

  /// git 環境は `.repository` 初期選択で 3 層切替直前に同期保存し、非 git 環境は `.workspace` 初期選択で
  /// `.repository` 層が読み取り案内（`customBodyFocusesCard == true`・`←` で root 復帰）になる。
  func testThreeLayerTabSwitchingSyncFlushAndNonGitReadOnlyFallback() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let debounce = DebounceQueue()
    let wsId = UUID()
    let gitDir = try makeDirectory("git-repo", git: true)
    let gitCtx = makeContext(store: store, dir: gitDir, workspaceId: wsId, debounce: debounce)
    let commonDir = try XCTUnwrap(gitCtx.repositoryTarget?.gitCommonDir)

    let palette = makePalette(context: gitCtx)
    palette.openSubpalette(.harnessInstructions)
    let ctrl = try XCTUnwrap(palette.activeSubpalette as? HarnessInstructionsSubpaletteController)

    XCTAssertEqual(ctrl.editor.activeLayer, .repository)
    XCTAssertFalse(palette.render.customBodyFocusesCard, "編集可能層ではカード器にキーを奪わせない")
    palette.render.onLeft()
    XCTAssertNotNil(palette.activeSubpalette, "編集可能層では ← で root へ戻らない")

    ctrl.editor.currentDraft = "リポジトリ方針"
    XCTAssertEqual(palette.render.segments[0].indicator, .dirty)
    XCTAssertNil(store.instruction(scope: .repository(commonDir)), "デバウンス発火前は未保存")

    // Tab で workspace 層へ移るとリポジトリ層が即座に同期保存される。
    XCTAssertTrue(palette.render.onTab())
    XCTAssertEqual(ctrl.editor.activeLayer, .workspace)
    XCTAssertEqual(store.instruction(scope: .repository(commonDir)), "リポジトリ方針")
    XCTAssertEqual(palette.render.segments[0].indicator, .saved)

    ctrl.editor.currentDraft = "WS 方針"
    palette.render.onTapSegment(2)  // グローバル層へ直接切替
    XCTAssertEqual(ctrl.editor.activeLayer, .global)
    XCTAssertEqual(store.instruction(scope: .workspace(wsId)), "WS 方針")

    XCTAssertTrue(palette.render.onBacktab())
    XCTAssertEqual(ctrl.editor.activeLayer, .workspace, "Shift+Tab で逆順巡回")

    // 非 git フォルダは workspace 初期選択、リポジトリ層は編集不可・customBodyFocusesCard = true・← で戻る。
    let plainDir = try makeDirectory("plain-dir", git: false)
    let nonGitPalette = makePalette(context: makeContext(store: store, dir: plainDir))
    nonGitPalette.openSubpalette(.harnessInstructions)
    let nonGitCtrl = try XCTUnwrap(
      nonGitPalette.activeSubpalette as? HarnessInstructionsSubpaletteController)

    XCTAssertEqual(nonGitCtrl.editor.activeLayer, .workspace)
    XCTAssertFalse(nonGitPalette.render.customBodyFocusesCard)

    nonGitPalette.render.onTapSegment(0)
    XCTAssertEqual(nonGitCtrl.editor.activeLayer, .repository)
    XCTAssertFalse(nonGitCtrl.editor.canEditActiveLayer)
    XCTAssertTrue(nonGitPalette.render.customBodyFocusesCard, "非 git 案内中はカード器へフォーカス")
    XCTAssertEqual(nonGitPalette.render.segments[0].indicator, .none)
    nonGitPalette.render.onLeft()
    XCTAssertNil(nonGitPalette.activeSubpalette, "編集不可タブでは ← で root へ戻れる")
  }

  /// 300ms デバウンス予約の合流・空/Unicode 空白のみの保存削除・クリアボタンの即時削除を検証する。
  func testDebouncedAutoSaveEmptyDeletionAndClearAction() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let debounce = DebounceQueue()
    let dir = try makeDirectory("debounce-repo", git: true)
    let ctx = makeContext(store: store, dir: dir, debounce: debounce)
    let commonDir = try XCTUnwrap(ctx.repositoryTarget?.gitCommonDir)

    let model = HarnessInstructionsEditorModel(
      context: ctx, localization: LocalizationStore(language: .ja))
    model.currentDraft = "1 回目"
    model.currentDraft = "2 回目"
    XCTAssertEqual(debounce.scheduledDelays, [0.3, 0.3])
    XCTAssertEqual(debounce.activeCount, 1, "連続編集で先行予約はキャンセルされる")
    XCTAssertEqual(model.indicator(for: .repository), .dirty)

    debounce.fireAllPending()
    XCTAssertEqual(store.instruction(scope: .repository(commonDir)), "2 回目")
    XCTAssertEqual(model.indicator(for: .repository), .saved)
    XCTAssertEqual(model.feedback, .saved)

    // Unicode 空白のみ（全角空白＋改行）の保存はレコード削除になる。
    model.currentDraft = "\u{3000} \n\t"
    debounce.fireAllPending()
    XCTAssertNil(store.instruction(scope: .repository(commonDir)), "空白のみ保存で DB レコード削除")
    XCTAssertEqual(model.feedback, .deleted)
    XCTAssertEqual(model.indicator(for: .repository), .none)

    // 保存済み状態からのクリアボタンで予約取消・即削除・syncRevision 更新。
    model.currentDraft = "消す対象"
    debounce.fireAllPending()
    model.currentDraft = "さらに未保存追記"
    let revBefore = model.syncRevision
    model.clearActiveLayer()

    XCTAssertEqual(debounce.activeCount, 0, "クリアで予約デバウンスをキャンセル")
    XCTAssertNil(store.instruction(scope: .repository(commonDir)))
    XCTAssertEqual(model.currentDraft, "")
    XCTAssertEqual(model.feedback, .deleted)
    XCTAssertEqual(model.syncRevision, revBefore + 1)
    XCTAssertFalse(model.canClear)
  }

  /// 1 MiB 境界・NUL 混入・80% バイト数表示閾値・DB 利用不可時の編集抑止と DB 非書込を守る。
  func testValidationBoundariesAndUnavailableStoreBlockWrites() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let debounce = DebounceQueue()
    let dir = try makeDirectory("validate-repo", git: true)
    let ctx = makeContext(store: store, dir: dir, debounce: debounce)
    let commonDir = try XCTUnwrap(ctx.repositoryTarget?.gitCommonDir)
    let model = HarnessInstructionsEditorModel(
      context: ctx, localization: LocalizationStore(language: .ja))

    let below80 = String(repeating: "a", count: HarnessInstructionText.maxBytes * 4 / 5 - 1)
    model.currentDraft = below80
    XCTAssertFalse(model.showsByteCount, "80% 未満はバイト数非表示")

    let exactMax = String(repeating: "a", count: HarnessInstructionText.maxBytes)
    model.currentDraft = exactMax
    XCTAssertTrue(model.showsByteCount, "80% 以上でバイト数表示")
    XCTAssertNil(model.activeValidationError, "1 MiB ちょうどは許容")
    debounce.fireAllPending()
    XCTAssertEqual(store.instruction(scope: .repository(commonDir)), exactMax)

    // 1 MiB + 1 B 超過: 先行デバウンス取消・エラー表示・DB 既存値を壊さない。
    model.currentDraft = exactMax + "x"
    XCTAssertEqual(
      model.activeValidationError, .tooLarge(actualBytes: HarnessInstructionText.maxBytes + 1))
    XCTAssertEqual(debounce.activeCount, 0)
    model.flushForLeave()
    XCTAssertEqual(store.instruction(scope: .repository(commonDir)), exactMax, "超過時は DB 非書込")

    // NUL 混入も同様に拒否し DB 非書込。
    model.currentDraft = "ok\u{0000}ng"
    XCTAssertEqual(model.activeValidationError, .containsNul)
    XCTAssertEqual(debounce.activeCount, 0)
    model.flushForLeave()
    XCTAssertEqual(store.instruction(scope: .repository(commonDir)), exactMax, "NUL 時は DB 非書込")

    // DB 利用不可時は全層編集不可かつ customBodyFocusesCard = true。
    let refusedStore = HarnessConfigStore(opening: .refused("locked"))
    let refusedPalette = makePalette(context: makeContext(store: refusedStore, dir: dir))
    refusedPalette.openSubpalette(.harnessInstructions)
    let refusedCtrl = try XCTUnwrap(
      refusedPalette.activeSubpalette as? HarnessInstructionsSubpaletteController)
    XCTAssertFalse(refusedCtrl.editor.isConfigAvailable)
    XCTAssertFalse(refusedCtrl.editor.canEdit(.repository))
    XCTAssertFalse(refusedCtrl.editor.canEdit(.workspace))
    XCTAssertFalse(refusedCtrl.editor.canEdit(.global))
    XCTAssertTrue(refusedPalette.render.customBodyFocusesCard)
  }

  /// `flushForLeave()` の冪等な同期保存と、`deinit` 時の予約デバウンス取消を検証する。
  func testFlushForLeaveIsIdempotentAndDeinitCancelsPendingDebounce() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let debounce = DebounceQueue()
    let dir = try makeDirectory("leave-repo", git: true)
    let ctx = makeContext(store: store, dir: dir, debounce: debounce)
    let commonDir = try XCTUnwrap(ctx.repositoryTarget?.gitCommonDir)

    do {
      let model = HarnessInstructionsEditorModel(
        context: ctx, localization: LocalizationStore(language: .ja))
      model.currentDraft = "離脱前保存"
      XCTAssertEqual(debounce.activeCount, 1)
      model.flushForLeave()
      model.flushForLeave()  // 2 回目は冪等 no-op
      XCTAssertEqual(debounce.activeCount, 0)
      XCTAssertEqual(store.instruction(scope: .repository(commonDir)), "離脱前保存")
    }

    // 破棄時は予約デバウンスをキャンセルし、未フラッシュの書きかけが後から DB を汚染しない。
    do {
      let tempModel = HarnessInstructionsEditorModel(
        context: ctx, localization: LocalizationStore(language: .ja))
      tempModel.currentDraft = "破棄されるべき未保存"
      XCTAssertEqual(debounce.activeCount, 1)
    }
    XCTAssertEqual(debounce.activeCount, 0, "deinit で予約デバウンスが取り消される")
    debounce.fireAllPending()
    XCTAssertEqual(store.instruction(scope: .repository(commonDir)), "離脱前保存")
  }

  /// 運転中の非破損書込失敗は `saveError` を示し、DB 破損による `isAvailable == false` 転落時は
  /// `onRebuildNeeded(true)` で編集不可状態へ切り替える。
  func testRuntimeWriteFailureAndDatabaseCorruptionHandling() throws {
    let folder = TestScratch.caseDir.appendingPathComponent("inst-fail/config", isDirectory: true)
    let seed = HarnessConfigStore.open(folder: folder)
    seed.close()

    let dbFile = folder.appendingPathComponent("db.sqlite")
    let raw = try SQLiteDatabase(url: dbFile)
    try raw.exec("PRAGMA journal_mode = DELETE; PRAGMA cache_size = 0;")
    let loaded = try HarnessConfigDatabase.verifyAndLoadInitial(raw)
    let store = HarnessConfigStore(
      opening: .opened(.init(database: HarnessConfigDatabase(raw), initialState: loaded)))
    defer { store.close() }

    try raw.exec(
      """
      CREATE TRIGGER block_repo_inst BEFORE INSERT ON repository_instructions
      BEGIN SELECT RAISE(ABORT, 'write-blocked'); END;
      """)

    let debounce = DebounceQueue()
    let dir = try makeDirectory("err-repo", git: true)
    let model = HarnessInstructionsEditorModel(
      context: makeContext(store: store, dir: dir, debounce: debounce),
      localization: LocalizationStore(language: .ja))
    var rebuildCalls: [Bool] = []
    model.onRebuildNeeded = { rebuildCalls.append($0) }

    model.currentDraft = "一時失敗"
    debounce.fireAllPending()
    XCTAssertNotNil(model.saveError, "非破損の書込失敗で saveError を表示")
    XCTAssertTrue(model.isConfigAvailable)
    XCTAssertTrue(rebuildCalls.isEmpty)

    // トリガーを解除し DB を実破損させると、次回書込で isAvailable == false へ転落し再構築を要求する。
    try raw.exec("DROP TRIGGER block_repo_inst;")
    let size =
      (try FileManager.default.attributesOfItem(atPath: dbFile.path)[.size] as? Int) ?? 4096
    let handle = try FileHandle(forUpdating: dbFile)
    try handle.seek(toOffset: 0)
    try handle.write(contentsOf: Data(repeating: 0xFF, count: size))
    try handle.close()
    try raw.exec("PRAGMA shrink_memory;")

    model.currentDraft = "破損後の書込"
    debounce.fireAllPending()
    XCTAssertFalse(model.isConfigAvailable)
    XCTAssertEqual(rebuildCalls, [true], "DB 破損転落時は refocus 付きで再構築し編集不可面へ切り替える")
  }

  /// 一時書込失敗後に別層へ切り替えても旧層のエラーと未保存下書きを保持し、
  /// DB 回復後の離脱フラッシュで全未保存層が保存される。
  func testWriteFailureBeforeLayerSwitchStillFlushesDirtyLayerOnLeave() throws {
    let folder = TestScratch.caseDir.appendingPathComponent("inst-bug/config", isDirectory: true)
    let seed = HarnessConfigStore.open(folder: folder)
    seed.close()

    let raw = try SQLiteDatabase(url: folder.appendingPathComponent("db.sqlite"))
    let loaded = try HarnessConfigDatabase.verifyAndLoadInitial(raw)
    let store = HarnessConfigStore(
      opening: .opened(.init(database: HarnessConfigDatabase(raw), initialState: loaded)))
    defer { store.close() }

    try raw.exec(
      """
      CREATE TRIGGER block_repo_once BEFORE INSERT ON repository_instructions
      BEGIN SELECT RAISE(ABORT, 'temporary-block'); END;
      """)

    let dir = try makeDirectory("bug-repo", git: true)
    let ctx = makeContext(store: store, dir: dir)
    let commonDir = try XCTUnwrap(ctx.repositoryTarget?.gitCommonDir)
    let model = HarnessInstructionsEditorModel(
      context: ctx, localization: LocalizationStore(language: .ja))

    model.currentDraft = "残るべきリポジトリ指示"
    model.selectLayer(.workspace)
    XCTAssertTrue(model.isDirty(for: .repository), "前提: リポジトリ層は未保存のまま残っている")
    XCTAssertNotNil(model.saveError(for: .repository), "切替時に失敗した旧層のエラーは層別に保持する")
    XCTAssertNil(model.saveError, "切替先の層にはエラーが漏れない")

    // 旧層へ戻ってもエラー表示が保持され、さらに別層も未保存のまま離脱すると全層が保存される。
    model.selectLayer(.repository)
    XCTAssertNotNil(model.saveError, "旧層へ戻ったとき層別エラーが維持される")
    model.selectLayer(.workspace)
    model.currentDraft = "同時に残る WS 指示"

    try raw.exec("DROP TRIGGER block_repo_once;")
    model.flushForLeave()

    XCTAssertEqual(
      store.instruction(scope: .repository(commonDir)), "残るべきリポジトリ指示",
      "離脱フラッシュでは未保存の全層が保存される")
    XCTAssertEqual(
      store.instruction(scope: .workspace(ctx.workspaceId)), "同時に残る WS 指示",
      "アクティブ層の未保存下書きも同時に保存される")
    XCTAssertNil(model.saveError(for: .repository), "保存成功後に層別エラーがクリアされる")
  }
}
