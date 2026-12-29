import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessInstructionsSettingsTests {
  func testUnsetLayerWhitespaceAndDraftClearNeverDeleteOrShowDeletedFeedback() throws {
    let folder = TestScratch.caseDir.appendingPathComponent(
      "inst-noop-del/config", isDirectory: true)
    let seed = HarnessConfigStore.open(folder: folder)
    seed.close()

    let raw = try SQLiteDatabase(url: folder.appendingPathComponent("db.sqlite"))
    let loaded = try HarnessConfigDatabase.verifyAndLoadInitial(raw)
    let store = HarnessConfigStore(
      opening: .opened(.init(database: HarnessConfigDatabase(raw), initialState: loaded)))
    defer { store.close() }

    let debounce = DebounceQueue()
    let dir = try makeDirectory("noop-del-repo", git: true)
    let ctx = makeContext(store: store, dir: dir, debounce: debounce)
    let commonDir = try XCTUnwrap(ctx.repositoryTarget?.gitCommonDir)
    let model = HarnessInstructionsEditorModel(
      context: ctx, localization: LocalizationStore(language: .ja))

    try raw.exec("PRAGMA query_only = ON;")

    model.currentDraft = " \u{3000}\n\t"
    XCTAssertFalse(model.isDirty(for: .repository), "未設定層への空白のみは未保存変更とみなさない")
    XCTAssertEqual(debounce.activeCount, 0, "不要なデバウンス予約を作らない")
    XCTAssertNil(model.feedback)
    model.flushForLeave()
    XCTAssertNil(model.saveError, "不要な DB DELETE が発行されない")
    XCTAssertNil(model.feedback)

    model.currentDraft = ""
    XCTAssertEqual(debounce.activeCount, 0)
    XCTAssertNil(model.feedback)
    XCTAssertNil(model.saveError)

    model.currentDraft = "未保存の下書き"
    XCTAssertTrue(model.canClear)
    XCTAssertEqual(debounce.activeCount, 1)
    let revBefore = model.syncRevision
    model.clearActiveLayer()
    XCTAssertEqual(debounce.activeCount, 0)
    XCTAssertEqual(model.currentDraft, "")
    XCTAssertEqual(model.syncRevision, revBefore + 1)
    XCTAssertNil(model.feedback, "未保存下書きクリアでは「削除済み」を出さない")
    XCTAssertNil(model.saveError, "未保存下書きクリアでは DB DELETE を行わない")

    try raw.exec("PRAGMA query_only = OFF;")
    model.currentDraft = "保存する指示"
    debounce.fireAllPending()
    XCTAssertEqual(store.instruction(scope: .repository(commonDir)), "保存する指示")

    model.currentDraft = " \u{3000} "
    debounce.fireAllPending()
    XCTAssertNil(store.instruction(scope: .repository(commonDir)))
    XCTAssertEqual(model.feedback, .deleted, "保存済み層の空白化では削除済みフィードバックを出す")

    try raw.exec("PRAGMA query_only = ON;")
    model.currentDraft = ""
    XCTAssertEqual(debounce.activeCount, 0, "削除完了後の空白消去で再予約しない")
    model.flushForLeave()
    XCTAssertNil(model.saveError, "削除完了後の空白消去で再 DELETE されない")
    XCTAssertNil(model.feedback, "削除完了後の空白消去で再び「削除済み」を出さない")
  }

  private struct CorruptibleStoreFixture {
    let store: HarnessConfigStore
    let raw: SQLiteDatabase
    let dbFile: URL
  }

  private func openCorruptibleStore(subdir: String) throws -> CorruptibleStoreFixture {
    let folder = TestScratch.caseDir.appendingPathComponent(
      "\(subdir)/config", isDirectory: true)
    let seed = HarnessConfigStore.open(folder: folder)
    seed.close()
    let dbFile = folder.appendingPathComponent("db.sqlite")
    let raw = try SQLiteDatabase(url: dbFile)
    try raw.exec("PRAGMA journal_mode = DELETE; PRAGMA cache_size = 0;")
    let loaded = try HarnessConfigDatabase.verifyAndLoadInitial(raw)
    let store = HarnessConfigStore(
      opening: .opened(.init(database: HarnessConfigDatabase(raw), initialState: loaded)))
    return CorruptibleStoreFixture(store: store, raw: raw, dbFile: dbFile)
  }

  private func corruptDatabaseExternally(_ fx: CorruptibleStoreFixture) throws {
    let size =
      (try FileManager.default.attributesOfItem(atPath: fx.dbFile.path)[.size] as? Int) ?? 4096
    let handle = try FileHandle(forUpdating: fx.dbFile)
    try handle.seek(toOffset: 0)
    try handle.write(contentsOf: Data(repeating: 0xFF, count: size))
    try handle.close()
    try fx.raw.exec("PRAGMA shrink_memory;")
    try? fx.store.setInstruction("external-trigger", scope: .global)
  }

  func testExternalDbCorruptionSyncsAvailabilityAndBlocksEdits() throws {
    let fx = try openCorruptibleStore(subdir: "inst-ext-corrupt")
    defer { fx.store.close() }
    let dir = try makeDirectory("ext-corrupt-repo", git: true)

    let editModel = HarnessInstructionsEditorModel(
      context: makeContext(store: fx.store, dir: dir),
      localization: LocalizationStore(language: .ja))
    var editRebuilds: [Bool] = []
    editModel.onRebuildNeeded = { editRebuilds.append($0) }

    let draftDebounce = DebounceQueue()
    let draftModel = HarnessInstructionsEditorModel(
      context: makeContext(store: fx.store, dir: dir, debounce: draftDebounce),
      localization: LocalizationStore(language: .ja))
    var draftRebuilds: [Bool] = []
    draftModel.onRebuildNeeded = { draftRebuilds.append($0) }
    draftModel.currentDraft = "未保存の下書き"
    XCTAssertTrue(draftModel.canClear, "前提: DB 破損前は未保存下書きのクリアが可能")

    try corruptDatabaseExternally(fx)
    XCTAssertFalse(fx.store.isAvailable, "前提: 外部経路で DB が利用不可になった")

    editModel.currentDraft = "破損後の打鍵"
    XCTAssertFalse(editModel.isConfigAvailable, "編集入口で isConfigAvailable を false へ同期する")
    XCTAssertEqual(editModel.currentDraft, "", "DB 利用不可転落後の打鍵は取り込まない")
    XCTAssertEqual(editRebuilds, [true], "DB 利用不可転落を通知して編集不可面へ切り替える")

    draftModel.clearActiveLayer()
    XCTAssertFalse(draftModel.isConfigAvailable, "クリア入口で isConfigAvailable を false へ同期する")
    XCTAssertEqual(draftModel.currentDraft, "未保存の下書き", "DB 利用不可転落後は未保存下書きを消さない")
    XCTAssertEqual(draftDebounce.activeCount, 0, "転落同期で予約デバウンスをキャンセルする")
    XCTAssertEqual(draftRebuilds, [true], "未保存下書きクリアでも再構築を要求して編集不可面へ切り替える")
  }

  func testExternalDbCorruptionSyncsBeforeDebouncedFlushAndLayerSwitch() throws {
    let fx = try openCorruptibleStore(subdir: "inst-pre-flush-corrupt")
    defer { fx.store.close() }
    let dir = try makeDirectory("pre-flush-corrupt-repo", git: true)

    let debouncedQueue = DebounceQueue()
    let debouncedModel = HarnessInstructionsEditorModel(
      context: makeContext(store: fx.store, dir: dir, debounce: debouncedQueue),
      localization: LocalizationStore(language: .ja))
    var debouncedRebuilds: [Bool] = []
    debouncedModel.onRebuildNeeded = { debouncedRebuilds.append($0) }
    debouncedModel.currentDraft = "予約中の下書き"
    XCTAssertEqual(debouncedQueue.activeCount, 1)

    let switchModel = HarnessInstructionsEditorModel(
      context: makeContext(store: fx.store, dir: dir),
      localization: LocalizationStore(language: .ja))
    var switchRebuilds: [Bool] = []
    switchModel.onRebuildNeeded = { switchRebuilds.append($0) }
    switchModel.currentDraft = "切替前の未保存下書き"

    try corruptDatabaseExternally(fx)
    XCTAssertFalse(fx.store.isAvailable, "前提: 外部経路で DB が利用不可になった")

    debouncedQueue.fireAllPending()
    XCTAssertFalse(debouncedModel.isConfigAvailable)
    XCTAssertEqual(debouncedRebuilds, [true])
    XCTAssertNil(debouncedModel.saveError, "事前同期により不要な DB 書込と saveError を起こさない")

    switchModel.selectLayer(.workspace)
    XCTAssertEqual(switchModel.activeLayer, .workspace)
    XCTAssertFalse(switchModel.isConfigAvailable)
    XCTAssertNil(switchModel.saveError(for: .repository), "事前同期により旧層へ不要な saveError を残さない")
    XCTAssertEqual(switchRebuilds, [true], "selectLayer 自身の再構築要求 1 回のみ発火する")
  }
}
