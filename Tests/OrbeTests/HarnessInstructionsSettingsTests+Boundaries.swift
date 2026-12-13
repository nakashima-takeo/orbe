import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ローカル指示エディタ（`HarnessInstructionsEditorModel`）の追加境界——未設定層への空白入力・
/// 未保存下書きクリアでの不要 DB 削除と「削除済み」誤表示の抑止、および外部要因での DB 破損同期を守る。
extension HarnessInstructionsSettingsTests {
  /// 未設定層へ空白・改行のみを入力・消去しても、未保存下書きをクリアしても、あるいは空白削除後に
  /// 残った空白を消去しても、不要な DB DELETE や「削除済み」バッジが発生しないことを検証する。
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

    // query_only = ON により、不要な DB 書込・DELETE が 1 回でも走れば saveError で即検出する。
    try raw.exec("PRAGMA query_only = ON;")

    // 1. 未設定層へ空白のみ入力・消去しても dirty / デバウンス予約 / DELETE / .deleted は起きない。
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

    // 2. 未設定層の未保存下書きをクリアしても DB DELETE を発行せず .deleted も出さない。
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

    // 3. 保存済み値を空白にして削除完了した直後、残った空白を空文字へ消しても再度 DELETE されない。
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

  /// ローカル指示を開いたまま外部経路で DB 破損（`configStore.isAvailable == false`）が起きたとき、
  /// 次回の編集・クリア操作で `isConfigAvailable` を同期し再構築を要求して操作を抑止する。
  func testExternalDbCorruptionSyncsAvailabilityAndBlocksEdits() throws {
    let folder = TestScratch.caseDir.appendingPathComponent(
      "inst-ext-corrupt/config", isDirectory: true)
    let seed = HarnessConfigStore.open(folder: folder)
    seed.close()

    let dbFile = folder.appendingPathComponent("db.sqlite")
    let raw = try SQLiteDatabase(url: dbFile)
    try raw.exec("PRAGMA journal_mode = DELETE; PRAGMA cache_size = 0;")
    let loaded = try HarnessConfigDatabase.verifyAndLoadInitial(raw)
    let store = HarnessConfigStore(
      opening: .opened(.init(database: HarnessConfigDatabase(raw), initialState: loaded)))
    defer { store.close() }

    let dir = try makeDirectory("ext-corrupt-repo", git: true)
    let model = HarnessInstructionsEditorModel(
      context: makeContext(store: store, dir: dir),
      localization: LocalizationStore(language: .ja))
    var rebuildCalls: [Bool] = []
    model.onRebuildNeeded = { rebuildCalls.append($0) }
    XCTAssertTrue(model.isConfigAvailable)

    // 外部経路での DB 破損を起こして store.isAvailable を false へ落とす。
    let size =
      (try FileManager.default.attributesOfItem(atPath: dbFile.path)[.size] as? Int) ?? 4096
    let handle = try FileHandle(forUpdating: dbFile)
    try handle.seek(toOffset: 0)
    try handle.write(contentsOf: Data(repeating: 0xFF, count: size))
    try handle.close()
    try raw.exec("PRAGMA shrink_memory;")
    try? store.setInstruction("external-trigger", scope: .global)
    XCTAssertFalse(store.isAvailable, "前提: 外部経路で DB が利用不可になった")

    model.currentDraft = "破損後の打鍵"
    XCTAssertFalse(model.isConfigAvailable, "操作入口で isConfigAvailable を false へ同期する")
    XCTAssertEqual(model.currentDraft, "", "DB 利用不可転落後の打鍵は取り込まない")
    XCTAssertEqual(rebuildCalls, [true], "DB 利用不可転落を通知して編集不可面へ切り替える")
  }
}
