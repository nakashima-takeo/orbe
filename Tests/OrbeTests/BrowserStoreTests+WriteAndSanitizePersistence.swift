import Foundation
import OrbeTestSupport
import SQLite3
import XCTest

@testable import Orbe

/// `BrowserDatabase` の 6 書き込み SQL 経路（`trimClosedTabs`・`updateTabPlacement`・`updateSpacePosition`・
/// `deleteTodayTabs`・`updateTabNavigation`・`updateTabTitle`）の DB 再オープン／生 DB 永続検証、および
/// URL 資格情報剥離とタイトル 256 スカラー上限サニタイズの書込・読込双方を守る。
extension BrowserStoreTests {
  /// 6 つの書き込み SQL 経路すべての結果がメモリだけでなく SQLite に永続化され、再オープン後も完全一致する。
  func testAllSixWriteSQLPathsPersistAcrossDatabaseReopen() throws {
    let t0 = Self.baseTime
    let t1 = t0.addingTimeInterval(120)
    let t2 = t0.addingTimeInterval(240)
    let t3 = t0.addingTimeInterval(360)

    let state = try populateAllSixWriteSQLPaths(t0: t0, t1: t1, t2: t2, t3: t3)

    // 1. 生 DB 直接照会: closed_tabs 行数が 50 件へ実際にトリムされ、自由スペース position も密連番化。
    do {
      let db = try rawDatabase()
      let closedRows = try db.select("SELECT COUNT(*) FROM closed_tabs", []) { $0.int64(at: 0) }
      XCTAssertEqual(
        closedRows, [Int64(BrowserStore.closedTabLimit)], "trimClosedTabs が SQLite 上で 50 件に制限")
      let spacePositions = try db.select(
        "SELECT position FROM spaces WHERE kind = 'free' ORDER BY position ASC", []
      ) { $0.int64(at: 0) }
      XCTAssertEqual(spacePositions, [0, 1], "updateSpacePosition が SQLite 上で密連番化")
    }

    // 2. 再オープン後の全 6 経路検証。
    let reopened = openStore(now: t3.addingTimeInterval(60))
    XCTAssertTrue(reopened.available)
    XCTAssertEqual(
      reopened.freeSpaces.map(\.id), state.remainingFreeSpaceIds,
      "削除後に残った自由スペースの順序が保持される")
    XCTAssertEqual(reopened.freeSpaces.map(\.position), [0, 1])

    // updateTabNavigation（非 nil URL）と updateTabTitle。
    let navTab = try XCTUnwrap(reopened.tab(id: state.navigatedTabId))
    XCTAssertEqual(navTab.url, url("/navigated"), "updateTabNavigation の非 nil URL が永続化される")
    XCTAssertEqual(navTab.title, "Retitled After Nav", "updateTabTitle が永続化される")
    XCTAssertEqual(navTab.lastActiveAt, t2)

    // updateTabPlacement（TODAY 並べ替え＋PINNED 降格と lastActiveAt）。
    let placedTabs = reopened.tabs(in: state.placementSpaceId, section: .today)
    XCTAssertEqual(
      placedTabs.map(\.id), [state.movedTodayId, state.firstTodayId, state.demotedPinId])
    XCTAssertEqual(placedTabs.map(\.position), [0, 1, 2])
    XCTAssertEqual(reopened.tab(id: state.movedTodayId)?.lastActiveAt, t0, "同区分並べ替えの時刻非更新が永続化")
    XCTAssertEqual(reopened.tab(id: state.demotedPinId)?.lastActiveAt, t2, "降格時の時刻更新が永続化")

    // deleteTodayTabs（TODAY 全消去・PINNED 生存）。
    XCTAssertTrue(
      reopened.tabs(in: state.clearedSpaceId, section: .today).isEmpty,
      "deleteTodayTabs で TODAY タブが DB から削除される")
    XCTAssertEqual(
      reopened.tabs(in: state.clearedSpaceId, section: .pinned).map(\.id), [state.survivingPinId],
      "deleteTodayTabs は PINNED タブを保持する")

    // trimClosedTabs（上限 50 件と LIFO 先頭・末尾）。
    XCTAssertEqual(reopened.closedTabs.count, BrowserStore.closedTabLimit)
    XCTAssertEqual(reopened.closedTabs.first?.url, url("/cleared-today"))
    XCTAssertEqual(reopened.closedTabs.last?.url, url("/trim/6"))
  }

  private struct SixPathsFixture {
    let remainingFreeSpaceIds: [UUID]
    let placementSpaceId: UUID
    let clearedSpaceId: UUID
    let navigatedTabId: UUID
    let firstTodayId: UUID
    let movedTodayId: UUID
    let demotedPinId: UUID
    let survivingPinId: UUID
  }

  private func populateAllSixWriteSQLPaths(
    t0: Date, t1: Date, t2: Date, t3: Date
  ) throws -> SixPathsFixture {
    let store = openStore(now: t0)
    let freeIds = store.freeSpaces.map(\.id)
    XCTAssertEqual(freeIds.count, 3)

    // updateSpacePosition: 先頭自由スペースを削除し残り 2 件を [0, 1] へ詰め直す。
    XCTAssertTrue(store.deleteFreeSpace(freeIds[0]).didPersist)
    let placementSpaceId = freeIds[1]
    let clearedSpaceId = freeIds[2]

    // updateTabNavigation（非 nil URL）＋ updateTabTitle。
    let navTab = try XCTUnwrap(
      store.openTab(
        in: placementSpaceId, section: .pinned, url: url("/initial"), title: "Initial",
        activate: true, now: t0
      ).value)
    XCTAssertTrue(
      store.updateTabNavigation(navTab.id, url: url("/navigated"), title: "Nav Title", now: t2)
        .didPersist)
    XCTAssertTrue(store.updateTabTitle(navTab.id, title: "Retitled After Nav").didPersist)

    // updateTabPlacement: TODAY 内並べ替えと PINNED → TODAY 降格。
    let firstToday = try XCTUnwrap(
      store.openTab(
        in: placementSpaceId, section: .today, url: url("/a"), activate: false, now: t0
      ).value)
    let movedToday = try XCTUnwrap(
      store.openTab(
        in: placementSpaceId, section: .today, url: url("/b"), activate: false, now: t0
      ).value)
    let demotedPin = try XCTUnwrap(
      store.openTab(
        in: placementSpaceId, section: .pinned, url: url("/pin"), activate: false, now: t0
      ).value)
    XCTAssertTrue(store.moveTab(movedToday.id, to: .today, index: 0, now: t1).didPersist)
    XCTAssertTrue(store.moveTab(demotedPin.id, to: .today, index: nil, now: t2).didPersist)

    // trimClosedTabs: 55 件閉鎖で 50 件へ切り捨て。
    for i in 0..<55 {
      let tmp = try XCTUnwrap(
        store.openTab(
          in: clearedSpaceId, section: .today, url: url("/trim/\(i)"), title: "Trim\(i)",
          activate: false, now: t0
        ).value)
      XCTAssertTrue(
        store.closeTab(tmp.id, recordClosed: true, now: t0.addingTimeInterval(Double(i))).didPersist
      )
    }

    // deleteTodayTabs: PINNED を残し TODAY 2 件（URL あり＋空）を一括消去。
    let survivingPin = try XCTUnwrap(
      store.openTab(
        in: clearedSpaceId, section: .pinned, url: url("/keep-pin"), title: "Keep",
        activate: false, now: t0
      ).value)
    _ = store.openTab(
      in: clearedSpaceId, section: .today, url: url("/cleared-today"), title: "ClearMe",
      activate: false, now: t0)
    _ = store.openTab(in: clearedSpaceId, section: .today, url: nil, activate: false, now: t0)
    XCTAssertEqual(store.clearTodayTabs(in: clearedSpaceId, now: t3).value?.count, 2)

    return SixPathsFixture(
      remainingFreeSpaceIds: [placementSpaceId, clearedSpaceId],
      placementSpaceId: placementSpaceId,
      clearedSpaceId: clearedSpaceId,
      navigatedTabId: navTab.id,
      firstTodayId: firstToday.id,
      movedTodayId: movedToday.id,
      demotedPinId: demotedPin.id,
      survivingPinId: survivingPin.id)
  }

  private struct CredentialWriteFixture {
    let spaceId: UUID
    let openTabId: UUID
    let navTabId: UUID
  }

  /// `tabs`・`closed_tabs` の書込・読込双方で URL 認証情報（`user:password@`）が剥離され、
  /// タイトルは制御文字除去＋256 スカラー上限へ正規化されることを生 DB 照会と再オープンで守る。
  func testCredentialsAndLongTitlesAreStrippedAndCappedOnDatabaseWriteAndRead() throws {
    let t0 = Self.baseTime
    let fixture = try populateCredentialAndTitleWriteCases(t0: t0)
    try assertRawSQLiteHasNoCredentialsOrOverlongTitles()
    try assertLegacyDatabaseReadStripsCredentialsAndCapsTitles(fixture: fixture, t0: t0)
  }

  private func populateCredentialAndTitleWriteCases(t0: Date) throws -> CredentialWriteFixture {
    let longTitle = " \u{202E}" + String(repeating: "T", count: 400)
    let expectedTitle = String(repeating: "T", count: BrowserTabDisplay.maxTitleLength)
    let openCredURL = try XCTUnwrap(URL(string: "https://alice:s3cr3t@docs.orbe.dev/open?k=1"))
    let navCredURL = try XCTUnwrap(URL(string: "https://bob:pw456@docs.orbe.dev/nav"))
    let closeCredURL = try XCTUnwrap(URL(string: "https://carol:pw789@docs.orbe.dev/closed"))

    let store = openStore(now: t0)
    let spaceId = try XCTUnwrap(store.freeSpaces.first?.id)
    let tab1 = try XCTUnwrap(
      store.openTab(
        in: spaceId, section: .pinned, url: openCredURL, title: longTitle, activate: true, now: t0
      ).value)
    XCTAssertEqual(tab1.url?.absoluteString, "https://docs.orbe.dev/open?k=1")
    XCTAssertEqual(tab1.title, expectedTitle)

    let tab2 = try XCTUnwrap(
      store.openTab(in: spaceId, section: .today, url: nil, activate: false, now: t0).value)
    let updatedNav = try XCTUnwrap(
      store.updateTabNavigation(tab2.id, url: navCredURL, title: longTitle, now: t0).value)
    XCTAssertEqual(updatedNav.url?.absoluteString, "https://docs.orbe.dev/nav")
    XCTAssertEqual(updatedNav.title, expectedTitle)
    let retitled = try XCTUnwrap(
      store.updateTabTitle(tab2.id, title: "\u{202E}" + String(repeating: "U", count: 350)).value)
    XCTAssertEqual(retitled.title, String(repeating: "U", count: BrowserTabDisplay.maxTitleLength))

    let tab3 = try XCTUnwrap(
      store.openTab(
        in: spaceId, section: .today, url: closeCredURL, title: longTitle, activate: false, now: t0
      ).value)
    XCTAssertTrue(store.closeTab(tab3.id, recordClosed: true, now: t0).didPersist)
    XCTAssertEqual(store.closedTabs.first?.url.absoluteString, "https://docs.orbe.dev/closed")
    XCTAssertEqual(store.closedTabs.first?.title, expectedTitle)
    return CredentialWriteFixture(spaceId: spaceId, openTabId: tab1.id, navTabId: tab2.id)
  }

  private func assertRawSQLiteHasNoCredentialsOrOverlongTitles() throws {
    let db = try rawDatabase()
    let storedTabURLs = try db.select("SELECT url FROM tabs WHERE url IS NOT NULL", []) {
      $0.text(at: 0)
    }
    let storedClosedURLs = try db.select("SELECT url FROM closed_tabs", []) { $0.text(at: 0) }
    for raw in (storedTabURLs + storedClosedURLs).compactMap({ $0 }) {
      XCTAssertFalse(raw.contains("@"), "SQLite に認証情報が平文永続化されていない: \(raw)")
    }
    let storedTitles = try db.select(
      "SELECT title FROM tabs UNION ALL SELECT title FROM closed_tabs", []
    ) { $0.text(at: 0) ?? "" }
    for title in storedTitles {
      XCTAssertLessThanOrEqual(title.unicodeScalars.count, BrowserTabDisplay.maxTitleLength)
    }
  }

  private func assertLegacyDatabaseReadStripsCredentialsAndCapsTitles(
    fixture: CredentialWriteFixture, t0: Date
  ) throws {
    let legacyTabId = UUID()
    let legacyTitle = "\u{202E}" + String(repeating: "L", count: 380)
    do {
      let db = try rawDatabase()
      try db.run(
        """
        INSERT INTO tabs (id, space_id, space_kind, section, position, url, title, created_at,
          last_active_at)
        VALUES (?, ?, 'free', 'today', 9, ?, ?, 0, 0)
        """,
        [
          .text(legacyTabId.uuidString), .text(fixture.spaceId.uuidString),
          .text("https://legacy:pass@docs.orbe.dev/legacy-tab"), .text(legacyTitle),
        ])
      try db.run(
        """
        INSERT INTO closed_tabs (url, title, original_space_id, closed_at)
        VALUES (?, ?, ?, 999)
        """,
        [
          .text("https://old:secret@docs.orbe.dev/legacy-closed"), .text(legacyTitle),
          .text(fixture.spaceId.uuidString),
        ])
    }

    let reopened = openStore(now: t0.addingTimeInterval(60))
    XCTAssertTrue(reopened.available)
    XCTAssertEqual(
      reopened.tab(id: fixture.openTabId)?.url?.absoluteString, "https://docs.orbe.dev/open?k=1")
    XCTAssertEqual(
      reopened.tab(id: fixture.navTabId)?.url?.absoluteString, "https://docs.orbe.dev/nav")
    let legacyTab = try XCTUnwrap(reopened.tab(id: legacyTabId))
    XCTAssertEqual(legacyTab.url?.absoluteString, "https://docs.orbe.dev/legacy-tab")
    XCTAssertEqual(legacyTab.title, String(repeating: "L", count: BrowserTabDisplay.maxTitleLength))
    let legacyClosed = try XCTUnwrap(
      reopened.closedTabs.first { $0.url.path == "/legacy-closed" })
    XCTAssertEqual(legacyClosed.url.absoluteString, "https://docs.orbe.dev/legacy-closed")
    XCTAssertEqual(
      legacyClosed.title, String(repeating: "L", count: BrowserTabDisplay.maxTitleLength))
  }
}
