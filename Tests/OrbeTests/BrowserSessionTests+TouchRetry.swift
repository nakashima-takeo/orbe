import Foundation
import OrbeTestSupport
import SQLite3
import XCTest

@testable import Orbe

/// `touchTabActiveIntoStore` が運転中 DB 破損による非永続転落直後に 1 回だけリトライして
/// 閲覧中 `TODAY` タブの `lastActiveAt` 更新と同一ターン掃討からの保護を守ること、および
/// 非破損エラー（`store.available == true`）では誤って再実行しないことを検証する。
extension BrowserSessionTests {
  func testTouchTabActiveRetriesOnceOnCorruptionFallbackAndDoesNotRetryOnNonCorruptionFailure()
    throws
  {
    let originalOverride = BrowserPersistence.folderOverride
    defer { BrowserPersistence.folderOverride = originalOverride }

    try assertTouchRetryOnCorruptionDuringClose()
    try assertTouchRetryOnCorruptionDuringOpen()
    try assertTouchDoesNotRetryOnNonCorruptionTriggerFailure()
  }

  private struct CorruptibleSession {
    let store: BrowserStore
    let db: SQLiteDatabase
    let dbFile: URL
    let session: BrowserSession
  }

  private func openCorruptiblePersistentSession(
    subpath: String, clock: @escaping () -> Date
  ) throws -> CorruptibleSession {
    let folder = TestScratch.caseDir.appendingPathComponent(subpath, isDirectory: true)
    BrowserPersistence.folderOverride = folder
    do {
      _ = openPersistentStore(now: clock())
    }
    let dbFile = folder.appendingPathComponent("db.sqlite")
    let rawDB = try SQLiteDatabase(url: dbFile)
    try rawDB.exec("PRAGMA journal_mode = DELETE; PRAGMA cache_size = 0;")
    let loaded = try BrowserDatabase.loadOrSeed(rawDB, language: .ja, now: clock())
    let store = BrowserStore(
      opening: .opened(
        BrowserDatabase.Opened(
          database: BrowserDatabase(rawDB), memory: loaded.memory,
          seededFreeSpaces: loaded.seededFreeSpaces)))
    let cleaner = BrowserTabCleaner(now: clock, arm: { _, _ in {} })
    let session = BrowserSession(store: store, cleaner: cleaner, now: clock)
    session.start(initialWorkspaceId: UUID())
    return CorruptibleSession(store: store, db: rawDB, dbFile: dbFile, session: session)
  }

  private func corruptDatabaseFile(_ dbFile: URL, db: SQLiteDatabase) throws {
    let size = try FileManager.default.attributesOfItem(atPath: dbFile.path)[.size] as? Int ?? 4096
    let handle = try FileHandle(forUpdating: dbFile)
    try handle.seek(toOffset: 0)
    try handle.write(contentsOf: Data(repeating: 0xFF, count: size))
    try handle.close()
    try db.exec("PRAGMA shrink_memory;")
  }

  /// 離脱側（`setBrowserOpen(false)` の `previous`）で破損が起きても、1 回リトライで `lastActiveAt` を
  /// 現在時刻へ更新し、同一ターン末尾の `cleaner.recount()` で 12 時間超過タブが即消滅しないことを守る。
  private func assertTouchRetryOnCorruptionDuringClose() throws {
    var clock = Self.baseTime
    let env = try openCorruptiblePersistentSession(
      subpath: "touch-retry-close/browser", clock: { clock })
    let (store, session) = (env.store, env.session)
    defer { session.stop(flushingActiveTab: false) }

    let space = try XCTUnwrap(store.freeSpaces.first)
    let tab = try XCTUnwrap(
      session.openTab(
        in: space.id, section: .today, url: URL(string: "https://docs.orbe.dev/close")!,
        activate: true))
    XCTAssertTrue(session.selectSpace(.free(space.id)))
    session.setBrowserOpen(true)

    clock = Self.baseTime.addingTimeInterval(BrowserStore.todayTabTTL + 60)
    try corruptDatabaseFile(env.dbFile, db: env.db)

    session.setBrowserOpen(false)
    XCTAssertFalse(store.available, "閉鎖時 touchTabActive で破損を検知し非永続へ転落する")
    XCTAssertNotNil(
      store.tab(id: tab.id), "非永続転落直後の 1 回リトライで lastActiveAt が更新され同一ターン掃討で消滅しない")
    XCTAssertEqual(store.tab(id: tab.id)?.lastActiveAt, clock)
  }

  /// 新表示側（`setBrowserOpen(true)` の `next`）で破損が起きても、1 回リトライで `lastActiveAt` が
  /// 現在時刻へ更新されることを守る。
  private func assertTouchRetryOnCorruptionDuringOpen() throws {
    var clock = Self.baseTime
    let env = try openCorruptiblePersistentSession(
      subpath: "touch-retry-open/browser", clock: { clock })
    let (store, session) = (env.store, env.session)
    defer { session.stop(flushingActiveTab: false) }

    let space = try XCTUnwrap(store.freeSpaces.first)
    let tab = try XCTUnwrap(
      session.openTab(
        in: space.id, section: .today, url: URL(string: "https://docs.orbe.dev/open")!,
        activate: true))
    XCTAssertTrue(session.selectSpace(.free(space.id)))
    XCTAssertFalse(session.isBrowserOpen)

    clock = Self.baseTime.addingTimeInterval(3600)
    try corruptDatabaseFile(env.dbFile, db: env.db)

    session.setBrowserOpen(true)
    XCTAssertFalse(store.available, "開放時 touchTabActive で破損を検知し非永続へ転落する")
    XCTAssertEqual(
      store.tab(id: tab.id)?.lastActiveAt, clock,
      "新表示側の 1 回リトライで lastActiveAt が現在時刻へ更新される")
  }

  /// 非破損エラー（トリガー拒否）では `store.available == true` のまま維持され、`lastActiveAt` を
  /// 不整合なメモリ更新で上書きしない対を守る。
  private func assertTouchDoesNotRetryOnNonCorruptionTriggerFailure() throws {
    var clock = Self.baseTime
    let env = try openCorruptiblePersistentSession(
      subpath: "touch-trigger-fail/browser", clock: { clock })
    let (store, session) = (env.store, env.session)
    defer { session.stop(flushingActiveTab: false) }

    let space = try XCTUnwrap(store.freeSpaces.first)
    let tab = try XCTUnwrap(
      session.openTab(
        in: space.id, section: .today, url: URL(string: "https://docs.orbe.dev/keep")!,
        activate: true))
    XCTAssertTrue(session.selectSpace(.free(space.id)))
    let initialLastActive = try XCTUnwrap(store.tab(id: tab.id)?.lastActiveAt)

    try env.db.exec(
      """
      CREATE TRIGGER block_touch_active BEFORE UPDATE OF last_active_at ON tabs
      BEGIN SELECT RAISE(ABORT, 'blocked-touch-active'); END;
      """)
    clock = Self.baseTime.addingTimeInterval(3600)
    session.setBrowserOpen(true)

    XCTAssertTrue(store.available, "非破損エラーでは非永続へ転落しない")
    XCTAssertEqual(
      store.tab(id: tab.id)?.lastActiveAt, initialLastActive,
      "store.available == true の失敗ではリトライでメモリのみ上書きしない")
  }

  /// `removeLocalSpace` で初回運転中 DB 破損が起きても、非永続転落直後の 1 回リトライで削除済み workspace の
  /// ローカルスペース・配下タブ・ランタイムを完全に解放・`invalidate()` し、非破損エラーでは誤削除しない。
  func testRemoveLocalSpaceRetriesOnceOnCorruptionAndReleasesRuntimeWithoutRetryingNonCorruption()
    throws
  {
    let originalOverride = BrowserPersistence.folderOverride
    defer { BrowserPersistence.folderOverride = originalOverride }

    try assertRemoveLocalSpaceRetriesOnCorruption()
    try assertRemoveLocalSpaceDoesNotRetryOnNonCorruptionFailure()
  }

  private func assertRemoveLocalSpaceRetriesOnCorruption() throws {
    let clock = Self.baseTime
    let env = try openCorruptiblePersistentSession(
      subpath: "remove-local-corrupt/browser", clock: { clock })
    let (store, session) = (env.store, env.session)
    defer { session.stop(flushingActiveTab: false) }

    let wsDoomed = UUID()
    let wsOther = UUID()
    session.syncCurrentWorkspace(wsDoomed, name: "Doomed")
    let localDoomed = try XCTUnwrap(store.localSpace(for: wsDoomed))
    let tab = try XCTUnwrap(
      session.openTab(
        in: localDoomed.id, section: .today, url: URL(string: "https://docs.orbe.dev/doomed")!,
        activate: true))
    let runtime = try XCTUnwrap(session.ensureRuntime(for: tab))
    XCTAssertFalse(runtime.isInvalidated, "前提: ランタイムが生成済み")
    session.syncCurrentWorkspace(wsOther, name: "Other")

    try corruptDatabaseFile(env.dbFile, db: env.db)
    session.removeLocalSpace(for: wsDoomed)

    XCTAssertFalse(store.available, "破損検知で非永続へ転落する")
    XCTAssertNil(store.localSpace(for: wsDoomed), "リトライでローカルスペースが解放される")
    XCTAssertNil(store.tab(id: tab.id), "配下タブが孤児残留しない")
    XCTAssertNil(session.runtimes[tab.id], "配下ランタイムが辞書から除去される")
    XCTAssertTrue(runtime.isInvalidated, "配下ランタイムが invalidate() される")
  }

  private func assertRemoveLocalSpaceDoesNotRetryOnNonCorruptionFailure() throws {
    let clock = Self.baseTime
    let env = try openCorruptiblePersistentSession(
      subpath: "remove-local-trigger-fail/browser", clock: { clock })
    let (store, session) = (env.store, env.session)
    defer { session.stop(flushingActiveTab: false) }

    let wsKeep = UUID()
    session.syncCurrentWorkspace(wsKeep, name: "Keep")
    let localKeep = try XCTUnwrap(store.localSpace(for: wsKeep))
    let tab = try XCTUnwrap(
      session.openTab(
        in: localKeep.id, section: .today, url: URL(string: "https://docs.orbe.dev/keep")!,
        activate: true))
    let runtime = try XCTUnwrap(session.ensureRuntime(for: tab))

    try env.db.exec(
      """
      CREATE TRIGGER block_delete_space BEFORE DELETE ON spaces
      BEGIN SELECT RAISE(ABORT, 'blocked-delete-space'); END;
      """)
    session.removeLocalSpace(for: wsKeep)

    XCTAssertTrue(store.available, "非破損エラーでは非永続へ転落しない")
    XCTAssertNotNil(store.localSpace(for: wsKeep), "非破損エラーではローカルスペースを誤削除しない")
    XCTAssertFalse(runtime.isInvalidated, "非破損エラーではランタイムを破棄しない")
  }
}
