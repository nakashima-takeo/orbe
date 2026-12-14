import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// スキルサブパレットの運転中書込失敗（一時エラー保持 vs DB 破損時の自動一覧 fail-closed 復帰）と
/// DB 利用不可・対象未解決バナーを守る。
extension HarnessSkillsSettingsTests {
  private struct CorruptibleStore {
    let store: HarnessConfigStore
    let raw: SQLiteDatabase
    let dbFile: URL
  }

  private func openCorruptibleStore(subdir: String) throws -> CorruptibleStore {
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
    return CorruptibleStore(store: store, raw: raw, dbFile: dbFile)
  }

  private func corruptDatabase(at dbFile: URL, raw: SQLiteDatabase) throws {
    let size =
      (try FileManager.default.attributesOfItem(atPath: dbFile.path)[.size] as? Int) ?? 4096
    let handle = try FileHandle(forUpdating: dbFile)
    try handle.seek(toOffset: 0)
    try handle.write(contentsOf: Data(repeating: 0xFF, count: size))
    try handle.close()
    try raw.exec("PRAGMA shrink_memory;")
  }

  /// 非破損の SQLite 書込拒否では詳細面に留まって `detailError` を表示し一覧復帰でクリアする一方、
  /// DB 破損による `!isAvailable` 転落時は信頼付与・取消・不在信頼取消のすべてで一覧へ fail-closed 復帰する。
  func testSkillWriteFailureAndRuntimeDbCorruptionFailClosedToList() throws {
    // 1. 一時書込失敗（トリガー）: 詳細面に留まり detailError 表示、一覧復帰でクリア。
    let fxTrig = try openCorruptibleStore(subdir: "skill-trig")
    defer { fxTrig.store.close() }
    try fxTrig.raw.exec(
      """
      CREATE TRIGGER block_skill_trust BEFORE INSERT ON repository_trust
      BEGIN SELECT RAISE(ABORT, 'trust-blocked'); END;
      """)
    let repoTrig = try makeDir("skill-trig-repo", git: true)
    try writeSkill(at: repoTrig.appendingPathComponent(".orbe/skills/check"), name: "check")
    let (pTrig, ctrlTrig) = try openSkills(context: makeContext(store: fxTrig.store, dir: repoTrig))
    pTrig.render.selected = try rowIndex(
      of: .skill(HarnessSkillIdentity(name: "check", source: .repository)), in: ctrlTrig)
    pTrig.render.onActivate()
    pTrig.render.onActivate()
    XCTAssertEqual(
      ctrlTrig.page, .detail(HarnessSkillIdentity(name: "check", source: .repository)))
    XCTAssertNotNil(ctrlTrig.detailError, "非破損エラーは詳細面へ表示する")
    pTrig.render.onLeft()
    XCTAssertNil(ctrlTrig.detailError, "一覧復帰で detailError をクリアする")

    // 2. スキル詳細の信頼付与中に DB 破損 → 再読込して一覧面へ fail-closed 復帰。
    let fx1 = try openCorruptibleStore(subdir: "skill-corrupt-trust")
    defer { fx1.store.close() }
    let repo1 = try makeDir("skill-corrupt-1", git: true)
    try writeSkill(at: repo1.appendingPathComponent(".orbe/skills/alpha"), name: "alpha")
    let (p1, ctrl1) = try openSkills(context: makeContext(store: fx1.store, dir: repo1))
    p1.render.selected = try rowIndex(
      of: .skill(HarnessSkillIdentity(name: "alpha", source: .repository)), in: ctrl1)
    p1.render.onActivate()
    try corruptDatabase(at: fx1.dbFile, raw: fx1.raw)
    p1.render.onActivate()
    XCTAssertEqual(ctrl1.page, .list, "信頼付与中の DB 破損で一覧へ fail-closed 復帰")
    XCTAssertFalse(ctrl1.catalog.full.isConfigAvailable)
    XCTAssertNotNil(ctrl1.overviewError)
    XCTAssertNil(ctrl1.detailError)
    XCTAssertEqual(p1.harnessSession?.catalogSummary.summary?.isConfigAvailable, false)

    // 3. スキル詳細の信頼取消中・不在信頼取消中の DB 破損も同様に一覧へ fail-closed 復帰。
    try verifyRevokeCorruptionFailsClosed(subdir: "skill-corrupt-revoke", absent: false)
    try verifyRevokeCorruptionFailsClosed(subdir: "skill-corrupt-absent", absent: true)
  }

  private func verifyRevokeCorruptionFailsClosed(subdir: String, absent: Bool) throws {
    let fx = try openCorruptibleStore(subdir: subdir)
    defer { fx.store.close() }
    let repo = try makeDir("\(subdir)-repo", git: true)
    let ctx = makeContext(store: fx.store, dir: repo)
    let scope = try XCTUnwrap(ctx.repositoryTarget?.scope)
    if absent {
      try fx.store.setTrust(
        scope: scope, kind: .skill, name: "gone", digestSHA256: String(repeating: "a", count: 64))
    } else {
      try writeSkill(at: repo.appendingPathComponent(".orbe/skills/live"), name: "live")
      let loaded = ctx.loadFullCatalog(config: fx.store.snapshot())
      let sha = try XCTUnwrap(loaded.full.skills.first?.digestSHA256)
      try fx.store.setTrust(scope: scope, kind: .skill, name: "live", digestSHA256: sha)
    }

    let (palette, ctrl) = try openSkills(context: ctx)
    let targetRow: HarnessSkillRows.RowKind =
      absent
      ? .absentTrust("gone")
      : .skill(HarnessSkillIdentity(name: "live", source: .repository))
    palette.render.selected = try rowIndex(of: targetRow, in: ctrl)
    palette.render.onActivate()
    XCTAssertNotEqual(ctrl.page, .list)

    try corruptDatabase(at: fx.dbFile, raw: fx.raw)
    palette.render.onDelete()
    XCTAssertEqual(ctrl.page, .list, "取消中の DB 破損（absent=\(absent)）で一覧へ fail-closed 復帰")
    XCTAssertFalse(ctrl.catalog.full.isConfigAvailable)
    XCTAssertNotNil(ctrl.overviewError)
    XCTAssertNil(ctrl.detailError)
  }

  /// DB 利用不可（`.refused`）時と対象リポジトリ未解決時に一覧警告行を表示し、
  /// DB 不可リポジトリスキルの詳細面では信頼・挿入・取消がすべて遮断されることを検証する。
  func testSkillListBannersForDbUnavailableAndUnresolvedTarget() throws {
    let repoDir = try makeDir("skill-refused", git: true)
    let userRoot = try makeDir("skill-refused-user", git: false)
    try writeSkill(at: repoDir.appendingPathComponent(".orbe/skills/repo-s"), name: "repo-s")
    try writeSkill(at: userRoot.appendingPathComponent("skills/user-s"), name: "user-s")

    var inserted = 0
    let refused = HarnessConfigStore(opening: .refused("locked"))
    let ctx = makeContext(
      store: refused, dir: repoDir, userRoot: userRoot,
      canInsert: { true },
      insert: { _ in
        inserted += 1
        return true
      })
    let (palette, ctrl) = try openSkills(context: ctx)
    XCTAssertTrue(palette.render.rows.first?.failure == true, "DB 利用不可の失敗バナー行が先頭に出る")
    XCTAssertFalse(palette.render.rows.first?.enabled ?? true)

    palette.render.selected = try rowIndex(
      of: .skill(HarnessSkillIdentity(name: "repo-s", source: .repository)), in: ctrl)
    palette.render.onActivate()
    palette.render.onActivate()
    palette.render.onDelete()
    XCTAssertEqual(inserted, 0, "DB 不可時はリポジトリスキルの詳細操作がすべて遮断される")

    // 対象未解決時は案内バナー行が出てユーザー層スキルのみ表示される。
    let openStore = HarnessConfigStore.open()
    defer { openStore.close() }
    let (unresolvedPalette, unresolvedCtrl) = try openSkills(
      context: makeContext(store: openStore, dir: nil, userRoot: userRoot))
    XCTAssertEqual(unresolvedCtrl.listRows.first, .banner)
    XCTAssertTrue(
      unresolvedCtrl.listRows.contains(
        .skill(HarnessSkillIdentity(name: "user-s", source: .user))))
    XCTAssertFalse(
      unresolvedCtrl.listRows.contains {
        if case .skill(let id) = $0 { return id.source == .repository }
        return false
      })
    XCTAssertFalse(unresolvedPalette.render.rows[0].enabled)
  }
}
