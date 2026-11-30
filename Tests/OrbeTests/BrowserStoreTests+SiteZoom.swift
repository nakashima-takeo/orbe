import Foundation
import OrbeTestSupport
import SQLite3
import XCTest

@testable import Orbe

/// サイト別表示倍率（`BrowserZoom`・`site_zooms` 疎永続化・プロファイル削除カスケード）、
/// ブラウザ DB の版 1 → 版 2 無損失マイグレーション、および `site_zooms` の制約・破損退避を守る。
///
/// 壊れると何が起きるか。既存版 1 DB が更新時に退避されてユーザーの全スペース・タブが失われる、
/// 表示倍率の 100% 戻しでゴミ行が残る、プロファイル削除後も訪問ホスト痕跡が DB へ残る、
/// あるいは不正な倍率・孤立行が DB 整合を壊す。
extension BrowserStoreTests {
  /// 表示倍率の 11 段階遷移は上下限（50%〜200%）で張り付き、範囲外・中間値も段階へ安全に収束する。
  func testBrowserZoomStepsAndClamping() {
    XCTAssertEqual(BrowserZoom.stepIn(from: 100), 110)
    XCTAssertEqual(BrowserZoom.stepIn(from: 200), 200)
    XCTAssertEqual(BrowserZoom.stepIn(from: 250), 200)
    XCTAssertEqual(BrowserZoom.stepIn(from: 30), 50)
    XCTAssertEqual(BrowserZoom.stepIn(from: 95), 100)

    XCTAssertEqual(BrowserZoom.stepOut(from: 100), 90)
    XCTAssertEqual(BrowserZoom.stepOut(from: 50), 50)
    XCTAssertEqual(BrowserZoom.stepOut(from: 10), 50)
    XCTAssertEqual(BrowserZoom.stepOut(from: 250), 200)
    XCTAssertEqual(BrowserZoom.stepOut(from: 105), 100)

    XCTAssertEqual(BrowserZoom.clamp(10), 50)
    XCTAssertEqual(BrowserZoom.clamp(250), 200)
    XCTAssertEqual(BrowserZoom.pageZoom(for: 125), 1.25, accuracy: 0.0001)
  }

  /// `site_zooms` のプロファイル別・ポート別独立、前後空白の対称正規化、100% 戻しの疎削除、
  /// 不正入力拒否、および `deleteProfile` 時のカスケード消去を守る。
  func testSiteZoomPersistenceSparsitySymmetryAndProfileDeletionCascade() throws {
    let t0 = Self.baseTime
    let personalId: UUID
    let workId: UUID

    // プロファイル別・ポート別独立＋範囲外クランプ＋前後空白の読出/保存対称＋100% 戻しの疎削除。
    do {
      let store = openStore(language: .ja, now: t0)
      (personalId, workId) = (store.profiles[0].id, store.profiles[1].id)
      assertSiteZoomStoreRules(store: store, personalId: personalId, workId: workId, now: t0)
    }

    // 排他ロック解放後に DB 直接確認: 100% 行なし・同値再設定で updated_at 非更新。
    do {
      let rows = try rawDatabase().select(
        "SELECT profile_id, host, zoom_percent, updated_at FROM site_zooms ORDER BY host", []
      ) { ($0.text(at: 0) ?? "", $0.text(at: 1) ?? "", $0.int(at: 2), $0.int64(at: 3)) }
      XCTAssertEqual(rows.count, 2, "100% に戻した行は DB から削除され 2 行だけ残る")
      let personalRow = rows.first { $0.0 == personalId.uuidString }
      XCTAssertEqual(personalRow?.1, "localhost:5173")
      XCTAssertEqual(personalRow?.2, 150)
      XCTAssertEqual(
        personalRow?.3, Int64(t0.timeIntervalSince1970 * 1000), "同値再設定は書き換えない")
    }

    // プロファイル削除で対象プロファイルの倍率のみ DB＋メモリ双方から消去され、付け替え先へ漏れない。
    do {
      let store = openStore(language: .ja, now: t0)
      XCTAssertTrue(store.deleteProfile(personalId, reassigningTo: workId, now: t0).didPersist)
      XCTAssertEqual(store.siteZoomPercent(profileId: personalId, host: "localhost:5173"), 100)
      XCTAssertEqual(store.siteZoomPercent(profileId: workId, host: "localhost:5173"), 50)
    }

    let remaining = try rawDatabase().select(
      "SELECT profile_id, host, zoom_percent FROM site_zooms", []
    ) { ($0.text(at: 0) ?? "", $0.text(at: 1) ?? "", $0.int(at: 2)) }
    XCTAssertEqual(remaining.count, 1)
    XCTAssertEqual(remaining.first?.0, workId.uuidString)
    XCTAssertEqual(remaining.first?.1, "localhost:5173")
    XCTAssertEqual(remaining.first?.2, 50)
  }

  private func assertSiteZoomStoreRules(
    store: BrowserStore, personalId: UUID, workId: UUID, now t0: Date
  ) {
    XCTAssertEqual(
      store.setSiteZoom(profileId: personalId, host: " localhost:5173 ", zoomPercent: 150, now: t0)
        .value, 150)
    XCTAssertEqual(
      store.setSiteZoom(profileId: personalId, host: "localhost:3000", zoomPercent: 300, now: t0)
        .value, 200)
    XCTAssertEqual(
      store.setSiteZoom(profileId: workId, host: "localhost:5173", zoomPercent: 20, now: t0).value,
      50)
    XCTAssertEqual(store.siteZoomPercent(profileId: personalId, host: "localhost:5173"), 150)
    XCTAssertEqual(store.siteZoomPercent(profileId: personalId, host: "  localhost:5173\n"), 150)
    XCTAssertEqual(store.siteZoomPercent(profileId: personalId, host: "localhost:3000"), 200)
    XCTAssertEqual(store.siteZoomPercent(profileId: workId, host: "localhost:5173"), 50)

    let same = store.setSiteZoom(
      profileId: personalId, host: "localhost:5173", zoomPercent: 150,
      now: t0.addingTimeInterval(600))
    XCTAssertEqual(same.value, 150)
    XCTAssertFalse(
      store.setSiteZoom(profileId: UUID(), host: "example.com", zoomPercent: 125, now: t0)
        .didSucceed)
    XCTAssertFalse(
      store.setSiteZoom(profileId: personalId, host: "   ", zoomPercent: 125, now: t0).didSucceed)
    XCTAssertTrue(
      store.setSiteZoom(profileId: personalId, host: "localhost:3000", zoomPercent: 100, now: t0)
        .didPersist)
    XCTAssertEqual(store.siteZoomPercent(profileId: personalId, host: "localhost:3000"), 100)
  }

  /// 版 1 スキーマ（`site_zooms`・`external_handoff_hosts` 不在・`user_version = 1`）の実 DB を開いたとき、
  /// 退避せず既存全データを無損失で維持したまま現行版へ移行し、`site_zooms` と `external_handoff_hosts` の読み書きができる。
  func testVersion1DatabaseMigratesLosslesslyToCurrentVersion() throws {
    let t0 = Self.baseTime
    let seed = Version1Seed(
      profileId: UUID(), spaceId: UUID(), tabId: UUID(), pendingId: UUID(),
      tabURL: url("/v1-keep"), closedURL: url("/v1-closed"))
    try seedVersion1Database(seed)

    do {
      let migrated = openStore(language: .ja, now: t0)
      XCTAssertTrue(migrated.available, "版 1 DB の移行が成功する")
      XCTAssertEqual(try quarantined(), [], "版 1 DB は退避されない")
      XCTAssertEqual(migrated.profiles.map(\.id), [seed.profileId])
      XCTAssertEqual(migrated.freeSpaces.map(\.id), [seed.spaceId])
      XCTAssertEqual(migrated.tabs.map(\.id), [seed.tabId])
      XCTAssertEqual(migrated.tabs.first?.url, seed.tabURL)
      XCTAssertEqual(migrated.activeTabId(in: seed.spaceId), seed.tabId)
      XCTAssertEqual(migrated.closedTabs.map(\.url), [seed.closedURL])
      XCTAssertEqual(migrated.pendingStoreRemovals.map(\.storeId), [seed.pendingId])
      XCTAssertEqual(migrated.sheetRatioBps, 6000)
      XCTAssertTrue(migrated.externalHandoffHosts.isEmpty)
      XCTAssertTrue(
        migrated.setSiteZoom(
          profileId: seed.profileId, host: "docs.orbe.dev", zoomPercent: 125, now: t0
        ).didPersist)
      XCTAssertTrue(
        migrated.setExternalHandoffHost("www.netflix.com", enabled: true, now: t0).didPersist)
    }

    let version = try rawDatabase().select("PRAGMA user_version", []) { $0.int(at: 0) }.first
    XCTAssertEqual(version, Int(BrowserPersistence.version), "マイグレーション後は最新 user_version")

    let reopened = openStore(language: .ja, now: t0.addingTimeInterval(60))
    XCTAssertTrue(reopened.available)
    XCTAssertEqual(reopened.siteZoomPercent(profileId: seed.profileId, host: "docs.orbe.dev"), 125)
    XCTAssertTrue(reopened.isExternalHandoffHost("www.netflix.com"))
  }

  /// `site_zooms` の SQLite CHECK 制約（100・範囲外・空ホスト）と、破損行（FK 違反・小文字 UUID・
  /// `site_zooms` 単独残存）の退避・再作成を守る。
  func testSiteZoomConstraintsAndCorruptionQuarantine() throws {
    let originalOverride = BrowserPersistence.folderOverride
    defer { BrowserPersistence.folderOverride = originalOverride }

    let profileId: UUID
    do {
      let store = openStore()
      profileId = try XCTUnwrap(store.profiles.first).id
    }
    do {
      let db = try rawDatabase()
      for (host, zoom, label) in [
        ("example.com", 100, "100% 行禁止"),
        ("example.com", 49, "下限未満禁止"),
        ("example.com", 201, "上限超過禁止"),
        ("   ", 125, "空ホスト禁止"),
      ] {
        XCTAssertThrowsError(
          try db.run(
            "INSERT INTO site_zooms (profile_id, host, zoom_percent, updated_at) VALUES (?, ?, ?, 1)",
            [.text(profileId.uuidString), .text(host), .integer(Int64(zoom))]),
          label)
      }
    }

    try assertQuarantined(
      caseName: "fk-site-zoom-profile", expectValidForeignKeys: false
    ) { raw, _ in
      try raw.run(
        "INSERT INTO site_zooms (profile_id, host, zoom_percent, updated_at) VALUES (?, 'a.test', 125, 1)",
        [.text(UUID().uuidString)])
    }
    try assertQuarantined(caseName: "lowercase-site-zoom-profile") { raw, seed in
      let alive = try XCTUnwrap(seed.profiles.first)
      try raw.exec(
        """
        UPDATE profiles SET id = LOWER(id);
        UPDATE spaces SET id = LOWER(id), profile_id = LOWER(profile_id);
        UPDATE tabs SET id = LOWER(id), space_id = LOWER(space_id);
        UPDATE space_active_tabs SET space_id = LOWER(space_id), tab_id = LOWER(tab_id);
        UPDATE browser_meta SET active_free_space_id = LOWER(active_free_space_id)
          WHERE active_free_space_id IS NOT NULL;
        """)
      try raw.run(
        "INSERT INTO site_zooms (profile_id, host, zoom_percent, updated_at) VALUES (?, 'a.test', 125, 1)",
        [.text(alive.id.uuidString.lowercased())])
    }
    try assertQuarantined(
      caseName: "orphan-site-zooms-only", expectValidForeignKeys: false
    ) { raw, _ in
      try raw.exec(
        """
        DELETE FROM browser_meta;
        DELETE FROM space_active_tabs;
        DELETE FROM closed_tabs;
        DELETE FROM tabs;
        DELETE FROM spaces;
        DELETE FROM profiles;
        """)
      try raw.run(
        "INSERT INTO site_zooms (profile_id, host, zoom_percent, updated_at) VALUES (?, 'a.test', 125, 1)",
        [.text(UUID().uuidString)])
    }
  }

  private struct Version1Seed {
    let profileId: UUID
    let spaceId: UUID
    let tabId: UUID
    let pendingId: UUID
    let tabURL: URL
    let closedURL: URL
  }

  private func seedVersion1Database(_ seed: Version1Seed) throws {
    let folder = try browserFolder()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let db = try SQLiteDatabase(url: folder.appendingPathComponent("db.sqlite"))
    let v1Schema = BrowserDatabase.schema
      .replacingOccurrences(of: BrowserDatabase.siteZoomsTableSQL, with: "")
      .replacingOccurrences(of: BrowserDatabase.externalHandoffHostsTableSQL, with: "")
    try db.exec("PRAGMA foreign_keys = ON;")
    try db.exec(v1Schema)
    try db.run(
      """
      INSERT INTO profiles (id, name, color, mcp_allowed, position, created_at)
      VALUES (?, 'work', 'blue', 1, 0, 100)
      """, [.text(seed.profileId.uuidString)])
    try db.run(
      """
      INSERT INTO spaces (id, kind, workspace_id, name, icon, profile_id, position, created_at)
      VALUES (?, 'free', NULL, '仕事', 'briefcase', ?, 0, 100)
      """, [.text(seed.spaceId.uuidString), .text(seed.profileId.uuidString)])
    try db.run(
      """
      INSERT INTO tabs (id, space_id, space_kind, section, position, url, title, created_at, last_active_at)
      VALUES (?, ?, 'free', 'today', 0, ?, 'V1', 100, 100)
      """,
      [
        .text(seed.tabId.uuidString), .text(seed.spaceId.uuidString),
        .text(seed.tabURL.absoluteString),
      ])
    try db.run(
      "INSERT INTO space_active_tabs (space_id, tab_id) VALUES (?, ?)",
      [.text(seed.spaceId.uuidString), .text(seed.tabId.uuidString)])
    try db.run(
      "INSERT INTO closed_tabs (url, title, original_space_id, closed_at) VALUES (?, 'Old', ?, 100)",
      [.text(seed.closedURL.absoluteString), .text(seed.spaceId.uuidString)])
    try db.run(
      """
      INSERT INTO browser_meta (id, active_space_kind, active_free_space_id, sheet_ratio_bps)
      VALUES (1, 'free', ?, 6000)
      """, [.text(seed.spaceId.uuidString)])
    try db.run(
      "INSERT INTO pending_store_removals (store_id, queued_at) VALUES (?, 100)",
      [.text(seed.pendingId.uuidString)])
    try db.exec("PRAGMA user_version = 1;")
  }
}
