import Foundation
import OrbeTestSupport
import SQLite3
import XCTest

@testable import Orbe

/// 外部ブラウザ自動転送ホスト（`external_handoff_hosts`・全プロファイル横断永続化）、
/// ブラウザ DB の版 2 → 版 3 無損失マイグレーション、および非正規・孤立破損行の退避を守る。
extension BrowserStoreTests {
  /// 自動転送ホストの初期空・正規化往復・同値 noop・解除・プロファイルおよびスペース削除非連動を守る。
  func testExternalHandoffHostPersistenceNormalizationAndCrossProfileSurvival() throws {
    let t0 = Self.baseTime
    let personalId: UUID
    let workId: UUID
    let extraSpaceId: UUID

    do {
      let store = openStore(language: .ja, now: t0)
      XCTAssertTrue(store.externalHandoffHosts.isEmpty, "初期状態は組み込み一覧を持たず空")
      (personalId, workId) = (store.profiles[0].id, store.profiles[1].id)
      extraSpaceId = try XCTUnwrap(store.freeSpaces.first).id

      for invalid in [
        "   ", "...", " example.com", ".example.com", "example.com..",
        "[[::1]]", ".[::1].", "[ example.com ]", "[   ]",
        "example.com:8080", "[::1]:8080", "a b", "https://example.com", "a..b.com",
      ] {
        XCTAssertFalse(
          store.setExternalHandoffHost(invalid, enabled: true, now: t0).didSucceed,
          "不正ホストを登録させない: \(invalid)")
      }

      XCTAssertEqual(
        store.setExternalHandoffHost("WWW.Netflix.COM.", enabled: true, now: t0),
        .persisted(true))
      XCTAssertEqual(
        store.setExternalHandoffHost("[::1]", enabled: true, now: t0),
        .persisted(true))
      XCTAssertTrue(store.isExternalHandoffHost("www.netflix.com"))
      XCTAssertTrue(store.isExternalHandoffHost("WWW.NETFLIX.COM"))
      XCTAssertFalse(store.isExternalHandoffHost("netflix.com"), "ポート無しホスト完全一致")
      XCTAssertTrue(store.isExternalHandoffHost("::1"))

      // 同値再設定は created_at を書き換えない noop。
      XCTAssertEqual(
        store.setExternalHandoffHost(
          "www.netflix.com", enabled: true, now: t0.addingTimeInterval(3600)),
        .persisted(true))
      XCTAssertEqual(
        store.setExternalHandoffHost("not-registered.test", enabled: false, now: t0),
        .persisted(false))
    }

    // 再起動後も保持され、created_at は初回登録時刻のまま。
    do {
      let rows = try rawDatabase().select(
        "SELECT host, created_at FROM external_handoff_hosts ORDER BY host", []
      ) { ($0.text(at: 0) ?? "", $0.int64(at: 1)) }
      XCTAssertEqual(rows.map(\.0), ["::1", "www.netflix.com"])
      XCTAssertEqual(rows.last?.1, Int64(t0.timeIntervalSince1970 * 1000))
    }

    // プロファイル・スペース削除でも全プロファイル横断ルールは失われず、明示解除のみ消える。
    do {
      let store = openStore(language: .ja, now: t0.addingTimeInterval(60))
      XCTAssertTrue(store.deleteFreeSpace(extraSpaceId).didPersist)
      XCTAssertTrue(store.deleteProfile(personalId, reassigningTo: workId, now: t0).didPersist)
      XCTAssertTrue(store.isExternalHandoffHost("www.netflix.com"))
      XCTAssertTrue(store.isExternalHandoffHost("::1"))
      XCTAssertEqual(
        store.setExternalHandoffHost("WWW.NETFLIX.COM", enabled: false, now: t0),
        .persisted(false))
      XCTAssertFalse(store.isExternalHandoffHost("www.netflix.com"))
    }

    let reopened = openStore(language: .ja, now: t0.addingTimeInterval(120))
    XCTAssertEqual(reopened.externalHandoffHosts, ["::1"])
  }

  /// 非永続フォールバック中（DB 非接続）の自動転送ホスト登録・noop・解除と、不正ホスト解除拒否を守る。
  func testExternalHandoffHostInMemoryModeAndInvalidDisable() {
    let store = BrowserStore.inMemory(language: .ja)
    XCTAssertEqual(
      store.setExternalHandoffHost("Example.COM.", enabled: true, now: Self.baseTime),
      .inMemory(true))
    XCTAssertEqual(
      store.setExternalHandoffHost("example.com", enabled: true, now: Self.baseTime),
      .inMemory(true))
    XCTAssertTrue(store.isExternalHandoffHost("example.com"))
    XCTAssertEqual(
      store.setExternalHandoffHost("example.com", enabled: false, now: Self.baseTime),
      .inMemory(false))
    XCTAssertFalse(store.isExternalHandoffHost("example.com"))
    XCTAssertEqual(store.setExternalHandoffHost("   ", enabled: false, now: Self.baseTime), .failed)
    XCTAssertEqual(
      store.setExternalHandoffHost("example.com:8080", enabled: false, now: Self.baseTime), .failed)
  }

  /// 版 2 スキーマ（`site_zooms` あり・`external_handoff_hosts` 不在・`user_version = 2`）を
  /// 退避せず無損失で版 3 へ移行し、既存データと新テーブルの読み書きが成り立つ。
  func testVersion2DatabaseMigratesLosslesslyToVersion3() throws {
    let t0 = Self.baseTime
    let profileId = UUID()
    let spaceId = UUID()
    let tabId = UUID()
    let tabURL = url("/v2-keep")

    let folder = try browserFolder()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let db = try SQLiteDatabase(url: folder.appendingPathComponent("db.sqlite"))
    try db.exec("PRAGMA foreign_keys = ON;")
    try db.exec(Self.frozenVersion2Schema)
    try db.run(
      """
      INSERT INTO profiles (id, name, color, mcp_allowed, position, created_at)
      VALUES (?, 'work', 'blue', 1, 0, 100)
      """, [.text(profileId.uuidString)])
    try db.run(
      """
      INSERT INTO spaces (id, kind, workspace_id, name, icon, profile_id, position, created_at)
      VALUES (?, 'free', NULL, '仕事', 'briefcase', ?, 0, 100)
      """, [.text(spaceId.uuidString), .text(profileId.uuidString)])
    try db.run(
      """
      INSERT INTO tabs (id, space_id, space_kind, section, position, url, title, created_at, last_active_at)
      VALUES (?, ?, 'free', 'today', 0, ?, 'V2', 100, 100)
      """, [.text(tabId.uuidString), .text(spaceId.uuidString), .text(tabURL.absoluteString)])
    try db.run(
      "INSERT INTO space_active_tabs (space_id, tab_id) VALUES (?, ?)",
      [.text(spaceId.uuidString), .text(tabId.uuidString)])
    try db.run(
      """
      INSERT INTO browser_meta (id, active_space_kind, active_free_space_id, sheet_ratio_bps)
      VALUES (1, 'free', ?, 5600)
      """, [.text(spaceId.uuidString)])
    try db.run(
      "INSERT INTO site_zooms (profile_id, host, zoom_percent, updated_at) VALUES (?, 'docs.orbe.dev', 125, 100)",
      [.text(profileId.uuidString)])
    try db.exec("PRAGMA user_version = 2;")

    do {
      let migrated = openStore(language: .ja, now: t0)
      XCTAssertTrue(migrated.available, "版 2 DB の移行が成功する")
      XCTAssertEqual(try quarantined(), [], "版 2 DB は退避されない")
      XCTAssertEqual(migrated.tabs.map(\.url), [tabURL])
      XCTAssertEqual(migrated.siteZoomPercent(profileId: profileId, host: "docs.orbe.dev"), 125)
      XCTAssertTrue(migrated.externalHandoffHosts.isEmpty)
      XCTAssertTrue(
        migrated.setExternalHandoffHost("direct.smbc.co.jp", enabled: true, now: t0).didPersist)
    }

    do {
      let db = try rawDatabase()
      let version = try db.select("PRAGMA user_version", []) { $0.int(at: 0) }.first
      XCTAssertEqual(version, 3, "マイグレーション後は user_version == 3")
      XCTAssertThrowsError(
        try db.run(
          "INSERT INTO external_handoff_hosts (host, created_at) VALUES ('   ', 1)", []),
        "v2→v3 移行後 DB で external_handoff_hosts 空ホスト禁止")
    }

    let reopened = openStore(language: .ja, now: t0.addingTimeInterval(60))
    XCTAssertTrue(reopened.isExternalHandoffHost("direct.smbc.co.jp"))
  }

  /// `external_handoff_hosts` の空ホスト CHECK 制約、非正規ホスト行、および単独残存破損行の退避を守る。
  func testExternalHandoffHostsConstraintsAndCorruptionQuarantine() throws {
    let originalOverride = BrowserPersistence.folderOverride
    defer { BrowserPersistence.folderOverride = originalOverride }

    do {
      _ = openStore()
    }
    do {
      let db = try rawDatabase()
      XCTAssertThrowsError(
        try db.run(
          "INSERT INTO external_handoff_hosts (host, created_at) VALUES ('   ', 1)", []),
        "空ホストは CHECK 制約で拒否される")
    }

    try assertQuarantined(caseName: "noncanonical-handoff-uppercase") { raw, _ in
      try raw.run(
        "INSERT INTO external_handoff_hosts (host, created_at) VALUES ('Example.COM', 1)", [])
    }
    try assertQuarantined(caseName: "noncanonical-handoff-trailing-dot") { raw, _ in
      try raw.run(
        "INSERT INTO external_handoff_hosts (host, created_at) VALUES ('example.com.', 1)", [])
    }
    for (name, badHost) in [
      ("noncanonical-handoff-leading-dot", ".example.com"),
      ("noncanonical-handoff-ipv6-brackets", "[::1]"),
      ("invalid-handoff-tab", "\t"),
      ("invalid-handoff-port", "example.com:8080"),
      ("invalid-handoff-ipv6-port", "[::1]:8080"),
      ("invalid-handoff-nested-brackets", "[[::1]]"),
      ("invalid-handoff-space", "a b"),
      ("invalid-handoff-uri", "https://example.com"),
    ] {
      try assertQuarantined(caseName: name) { raw, _ in
        try raw.run(
          "INSERT INTO external_handoff_hosts (host, created_at) VALUES (?, 1)", [.text(badHost)])
      }
    }
    try assertQuarantined(caseName: "orphan-handoff-only") { raw, _ in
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
        "INSERT INTO external_handoff_hosts (host, created_at) VALUES ('example.com', 1)", [])
    }
  }

  private static let frozenVersion2Schema =
    frozenVersion1Schema
      + """

      CREATE TABLE site_zooms (
        profile_id   TEXT    NOT NULL REFERENCES profiles (id) ON DELETE CASCADE,
        host         TEXT    NOT NULL CHECK (length(trim(host)) > 0),
        zoom_percent INTEGER NOT NULL CHECK (zoom_percent BETWEEN 50 AND 200 AND zoom_percent <> 100),
        updated_at   INTEGER NOT NULL,
        PRIMARY KEY (profile_id, host)
      ) WITHOUT ROWID;
      """
}
