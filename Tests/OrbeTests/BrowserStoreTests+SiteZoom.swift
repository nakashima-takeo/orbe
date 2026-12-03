import Foundation
import OrbeTestSupport
import SQLite3
import XCTest

@testable import Orbe

/// サイト別表示倍率（`BrowserZoom`・`site_zooms` 疎永続化・プロファイル削除カスケード）、
/// ブラウザ DB の版 1 → 版 3 無損失マイグレーション、および `site_zooms` の制約・破損退避を守る。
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

  /// `site_zooms` のプロファイル別・ポート別独立、ホストキー正規化と不正入力拒否、100% 戻しの疎削除、
  /// 既存行の上書き更新（`ON CONFLICT ... DO UPDATE`）、および `deleteProfile` 時のカスケード消去を守る。
  func testSiteZoomPersistenceSparsitySymmetryAndProfileDeletionCascade() throws {
    let t0 = Self.baseTime
    let t1 = t0.addingTimeInterval(1200)
    let personalId: UUID
    let workId: UUID

    // プロファイル別・ポート別独立＋範囲外クランプ＋ホスト正規化/不正拒否＋100% 戻しの疎削除。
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
      XCTAssertEqual(personalRow?.3, BrowserPersistence.millis(t0), "同値再設定は書き換えない")
    }

    // 既存の非 100% 行を別倍率へ更新すると ON CONFLICT DO UPDATE で値と updated_at のみ上書きされる。
    do {
      let store = openStore(language: .ja, now: t1)
      XCTAssertEqual(
        store.setSiteZoom(
          profileId: personalId, host: "localhost.:5173", zoomPercent: 175, now: t1),
        .persisted(175))
      XCTAssertEqual(store.siteZoomPercent(profileId: personalId, host: "localhost:5173"), 175)
    }
    do {
      let rows = try rawDatabase().select(
        "SELECT profile_id, host, zoom_percent, updated_at FROM site_zooms", []
      ) { ($0.text(at: 0) ?? "", $0.text(at: 1) ?? "", $0.int(at: 2), $0.int64(at: 3)) }
      XCTAssertEqual(rows.count, 2, "既存行更新で行数は増えない")
      let personalRow = rows.first { $0.0 == personalId.uuidString }
      let workRow = rows.first { $0.0 == workId.uuidString }
      XCTAssertEqual(personalRow?.2, 175)
      XCTAssertEqual(personalRow?.3, BrowserPersistence.millis(t1), "更新時は updated_at も更新される")
      XCTAssertEqual(workRow?.2, 50)
      XCTAssertEqual(workRow?.3, BrowserPersistence.millis(t0), "他プロファイル行の updated_at は不変")
    }

    // 再オープン後の更新値確認＋プロファイル削除で対象プロファイルのみ DB＋メモリ双方から消去する。
    do {
      let store = openStore(language: .ja, now: t1)
      XCTAssertEqual(store.siteZoomPercent(profileId: personalId, host: "localhost:5173"), 175)
      XCTAssertTrue(store.deleteProfile(personalId, reassigningTo: workId, now: t1).didPersist)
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
      store.setSiteZoom(profileId: personalId, host: "LOCALHOST:5173", zoomPercent: 150, now: t0)
        .value, 150)
    XCTAssertEqual(
      store.setSiteZoom(profileId: personalId, host: "localhost:3000", zoomPercent: 300, now: t0)
        .value, 200)
    XCTAssertEqual(
      store.setSiteZoom(profileId: workId, host: "localhost:5173", zoomPercent: 20, now: t0).value,
      50)
    XCTAssertEqual(store.siteZoomPercent(profileId: personalId, host: "localhost:5173"), 150)
    XCTAssertEqual(store.siteZoomPercent(profileId: personalId, host: "localhost.:5173"), 150)
    XCTAssertEqual(store.siteZoomPercent(profileId: personalId, host: "  localhost:5173\n"), 100)
    XCTAssertEqual(store.siteZoomPercent(profileId: personalId, host: "localhost:3000"), 200)
    XCTAssertEqual(store.siteZoomPercent(profileId: workId, host: "localhost:5173"), 50)

    // 裸 IPv6 と角括弧付き IPv6 は同一の正準キーへ統一される。
    XCTAssertEqual(
      store.setSiteZoom(profileId: personalId, host: "2001:DB8::1", zoomPercent: 125, now: t0)
        .value, 125)
    XCTAssertEqual(store.siteZoomPercent(profileId: personalId, host: "[2001:db8::1]"), 125)
    XCTAssertTrue(
      store.setSiteZoom(profileId: personalId, host: "[2001:DB8::1]", zoomPercent: 100, now: t0)
        .didPersist)
    XCTAssertEqual(store.siteZoomPercent(profileId: personalId, host: "2001:db8::1"), 100)

    let same = store.setSiteZoom(
      profileId: personalId, host: "localhost:5173", zoomPercent: 150,
      now: t0.addingTimeInterval(600))
    XCTAssertEqual(same.value, 150)
    XCTAssertFalse(
      store.setSiteZoom(profileId: UUID(), host: "example.com", zoomPercent: 125, now: t0)
        .didSucceed)
    for badHost in [
      "   ", " localhost:5173 ", ".example.com", "example.com..", "example.com:0", "[::1]:65536",
    ] {
      XCTAssertFalse(
        store.setSiteZoom(profileId: personalId, host: badHost, zoomPercent: 125, now: t0)
          .didSucceed,
        "不正なホストキーは拒否する: \(badHost)")
    }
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

    do {
      let db = try rawDatabase()
      let version = try db.select("PRAGMA user_version", []) { $0.int(at: 0) }.first
      XCTAssertEqual(version, Int(BrowserPersistence.version), "マイグレーション後は最新 user_version")
      assertSiteZoomCheckConstraints(in: db, profileId: seed.profileId, prefix: "v1→v3 移行後 DB")
      XCTAssertThrowsError(
        try db.run(
          "INSERT INTO external_handoff_hosts (host, created_at) VALUES ('   ', 1)", []),
        "v1→v3 移行後 DB で external_handoff_hosts 空ホスト禁止")
    }

    let reopened = openStore(language: .ja, now: t0.addingTimeInterval(60))
    XCTAssertTrue(reopened.available)
    XCTAssertEqual(reopened.siteZoomPercent(profileId: seed.profileId, host: "docs.orbe.dev"), 125)
    XCTAssertTrue(reopened.isExternalHandoffHost("www.netflix.com"))
  }

  /// `site_zooms` の SQLite CHECK 制約（100・範囲外・空ホスト）と、破損行（FK 違反・大小文字不一致 FK・
  /// `readSiteZooms()` 実到達の非正規/不正ホスト・`site_zooms` 単独残存）の退避・再作成を守る。
  func testSiteZoomConstraintsAndCorruptionQuarantine() throws {
    let originalOverride = BrowserPersistence.folderOverride
    defer { BrowserPersistence.folderOverride = originalOverride }

    let profileId: UUID
    do {
      let store = openStore()
      profileId = try XCTUnwrap(store.profiles.first).id
    }
    do {
      assertSiteZoomCheckConstraints(in: try rawDatabase(), profileId: profileId, prefix: "新規 DB")
    }

    try assertQuarantined(
      caseName: "fk-site-zoom-profile", expectValidForeignKeys: false
    ) { raw, _ in
      try self.insertRawSiteZoom(raw, profileId: UUID().uuidString, host: "a.test")
    }
    try assertQuarantined(
      caseName: "fk-case-mismatch-site-zoom-profile", expectValidForeignKeys: false
    ) { raw, seed in
      let alive = try XCTUnwrap(seed.profiles.first)
      try self.insertRawSiteZoom(raw, profileId: alive.id.uuidString.lowercased(), host: "a.test")
    }
    try assertInvalidSiteZoomHostQuarantine()
    try assertQuarantined(
      caseName: "orphan-site-zooms-only", expectValidForeignKeys: false
    ) { raw, _ in
      try raw.exec(
        """
        DELETE FROM browser_meta; DELETE FROM space_active_tabs; DELETE FROM closed_tabs;
        DELETE FROM tabs; DELETE FROM spaces; DELETE FROM profiles;
        """)
      try self.insertRawSiteZoom(raw, profileId: UUID().uuidString, host: "a.test")
    }
  }

  private func assertInvalidSiteZoomHostQuarantine() throws {
    for (name, badHost) in [
      ("noncanonical-site-zoom-uppercase", "Example.COM"),
      ("noncanonical-site-zoom-trailing-dot", "localhost.:5173"),
      ("invalid-site-zoom-surrounding-space", " localhost:5173 "),
      ("invalid-site-zoom-tab", "\t"),
      ("invalid-site-zoom-leading-dot", ".example.com"),
      ("noncanonical-site-zoom-unbracketed-ipv6", "::1"),
      ("invalid-site-zoom-port-zero", "example.com:0"),
      ("invalid-site-zoom-port-overflow", "example.com:65536"),
      ("invalid-site-zoom-uri", "https://example.com"),
    ] {
      try assertQuarantined(caseName: name) { raw, seed in
        let alive = try XCTUnwrap(seed.profiles.first)
        try self.insertRawSiteZoom(raw, profileId: alive.id.uuidString, host: badHost)
      }
    }
  }

  private func assertSiteZoomCheckConstraints(
    in db: SQLiteDatabase, profileId: UUID, prefix: String
  ) {
    for (host, zoom, label) in [
      ("example.com", 100, "100% 行禁止"), ("example.com", 49, "下限未満禁止"),
      ("example.com", 201, "上限超過禁止"), ("   ", 125, "空ホスト禁止"),
    ] {
      XCTAssertThrowsError(
        try insertRawSiteZoom(db, profileId: profileId.uuidString, host: host, zoom: zoom),
        "\(prefix): \(label)")
    }
  }

  private func insertRawSiteZoom(
    _ db: SQLiteDatabase, profileId: String, host: String, zoom: Int = 125
  ) throws {
    try db.run(
      "INSERT INTO site_zooms (profile_id, host, zoom_percent, updated_at) VALUES (?, ?, ?, 1)",
      [.text(profileId), .text(host), .integer(Int64(zoom))])
  }

  private struct Version1Seed {
    let profileId, spaceId, tabId, pendingId: UUID
    let tabURL, closedURL: URL
  }

  private func seedVersion1Database(_ seed: Version1Seed) throws {
    let folder = try browserFolder()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let db = try SQLiteDatabase(url: folder.appendingPathComponent("db.sqlite"))
    try db.exec("PRAGMA foreign_keys = ON;")
    try db.exec(Self.frozenVersion1Schema)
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

  static let frozenVersion1Schema = """
    CREATE TABLE profiles (
      id          TEXT    PRIMARY KEY,
      name        TEXT    NOT NULL CHECK (length(trim(name)) > 0),
      color       TEXT    NOT NULL CHECK (color IN ('green', 'blue', 'amber', 'purple', 'pink', 'teal')),
      mcp_allowed INTEGER NOT NULL CHECK (mcp_allowed IN (0, 1)),
      position    INTEGER NOT NULL CHECK (position >= 0),
      created_at  INTEGER NOT NULL
    ) WITHOUT ROWID;

    CREATE TABLE spaces (
      id           TEXT    PRIMARY KEY,
      kind         TEXT    NOT NULL CHECK (kind IN ('free', 'local')),
      workspace_id TEXT,
      name         TEXT    NOT NULL,
      icon         TEXT    NOT NULL CHECK (icon IN ('person', 'briefcase', 'search', 'globe', 'code', 'star', 'local')),
      profile_id   TEXT    NOT NULL REFERENCES profiles (id),
      position     INTEGER NOT NULL CHECK (position >= 0),
      created_at   INTEGER NOT NULL,
      CHECK ((kind = 'local') = (workspace_id IS NOT NULL)),
      CHECK (kind = 'local' OR length(trim(name)) > 0),
      CHECK ((kind = 'local') = (icon = 'local')),
      UNIQUE (id, kind)
    ) WITHOUT ROWID;
    CREATE UNIQUE INDEX spaces_workspace ON spaces (workspace_id) WHERE workspace_id IS NOT NULL;
    CREATE INDEX spaces_profile ON spaces (profile_id);
    CREATE INDEX spaces_free_order ON spaces (position, created_at) WHERE kind = 'free';

    CREATE TABLE tabs (
      id             TEXT    PRIMARY KEY,
      space_id       TEXT    NOT NULL,
      space_kind     TEXT    NOT NULL CHECK (space_kind IN ('free', 'local')),
      section        TEXT    NOT NULL CHECK (section IN ('favorite', 'pinned', 'today')),
      position       INTEGER NOT NULL CHECK (position >= 0),
      url            TEXT,
      title          TEXT    NOT NULL DEFAULT '',
      created_at     INTEGER NOT NULL,
      last_active_at INTEGER NOT NULL,
      CHECK (NOT (space_kind = 'local' AND section = 'favorite')),
      FOREIGN KEY (space_id, space_kind) REFERENCES spaces (id, kind) ON DELETE CASCADE,
      UNIQUE (space_id, id)
    ) WITHOUT ROWID;
    CREATE INDEX tabs_space_section ON tabs (space_id, section, position, created_at);
    CREATE INDEX tabs_today_expiry ON tabs (last_active_at) WHERE section = 'today';

    CREATE TABLE space_active_tabs (
      space_id TEXT PRIMARY KEY REFERENCES spaces (id) ON DELETE CASCADE,
      tab_id   TEXT NOT NULL,
      FOREIGN KEY (space_id, tab_id) REFERENCES tabs (space_id, id) ON DELETE CASCADE
    ) WITHOUT ROWID;

    CREATE TABLE closed_tabs (
      id                INTEGER PRIMARY KEY AUTOINCREMENT,
      url               TEXT    NOT NULL CHECK (length(trim(url)) > 0),
      title             TEXT    NOT NULL DEFAULT '',
      original_space_id TEXT    NOT NULL REFERENCES spaces (id) ON DELETE CASCADE,
      closed_at         INTEGER NOT NULL
    );
    CREATE INDEX closed_tabs_space ON closed_tabs (original_space_id);

    CREATE TABLE browser_meta (
      id                   INTEGER PRIMARY KEY CHECK (id = 1),
      active_space_kind    TEXT    NOT NULL CHECK (active_space_kind IN ('free', 'local')),
      active_free_space_id TEXT,
      sheet_ratio_bps      INTEGER NOT NULL DEFAULT 5200 CHECK (sheet_ratio_bps BETWEEN 2800 AND 8400),
      CHECK ((active_space_kind = 'free') = (active_free_space_id IS NOT NULL)),
      FOREIGN KEY (active_free_space_id, active_space_kind) REFERENCES spaces (id, kind)
    ) WITHOUT ROWID;

    CREATE TABLE pending_store_removals (
      store_id  TEXT    PRIMARY KEY,
      queued_at INTEGER NOT NULL
    ) WITHOUT ROWID;
    """
}
