import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 役割 4 面（詳細・不在信頼・割り当て編集・モデル選択）での運転中 DB 破損 fail-closed 復帰と、
/// スキル・役割の信頼付与／改ざん／取消・役割割り当て変更の実行時即時反映（エンドツーエンド）を守る。
extension HarnessRolesSettingsTests {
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

  struct RoleCorruptionEnv {
    let palette: SettingsPaletteModel
    let ctrl: HarnessRolesSubpaletteController
    let repoDir: URL
    let ctx: HarnessSettingsContext
  }

  /// 役割詳細・不在信頼・割り当て編集・モデル選択の 4 面すべてで運転中 DB 破損が起きたとき、
  /// 再読込のうえ一覧面へ fail-closed 復帰して `overviewError` と DB 利用不可を反映することを検証する。
  func testRoleDetailAbsentAssignmentAndModelPickerFailClosedOnDbCorruption() throws {
    // 1. 役割詳細（信頼付与）
    try verifyRoleCorruption(subdir: "role-corrupt-detail", expectedList: .catalog) { env in
      try writeRole(at: env.repoDir.appendingPathComponent(".orbe/roles/r1.md"))
      env.ctrl.reloadCatalog()
      env.palette.rebuildFromSubpalette(refocus: false)
      let id = HarnessRoleIdentity(name: "r1", source: .repository)
      env.palette.render.selected = try catalogRowIndex(of: .role(id), in: env.ctrl)
      env.palette.render.onActivate()
      return { env.palette.render.onActivate() }
    }

    // 2. 不在信頼（取消）
    try verifyRoleCorruption(subdir: "role-corrupt-absent", expectedList: .catalog) { env in
      let scope = try XCTUnwrap(env.ctx.repositoryTarget?.scope)
      try env.ctx.configStore.setTrust(
        scope: scope, kind: .role, name: "gone-r", digestSHA256: String(repeating: "a", count: 64))
      env.ctrl.reloadCatalog()
      env.palette.rebuildFromSubpalette(refocus: false)
      env.palette.render.selected = try catalogRowIndex(of: .absentTrust("gone-r"), in: env.ctrl)
      env.palette.render.onActivate()
      return { env.palette.render.onDelete() }
    }

    // 3. 割り当て編集（CLI 保存）
    try verifyRoleCorruption(subdir: "role-corrupt-assign", expectedList: .assignments) { env in
      try writeRole(at: env.repoDir.appendingPathComponent(".orbe/roles/r3.md"))
      env.ctrl.reloadCatalog()
      env.palette.rebuildFromSubpalette(refocus: false)
      env.palette.render.onTapSegment(1)
      env.palette.render.selected = try assignListRowIndex(of: "r3", in: env.ctrl)
      env.palette.render.onActivate()
      env.palette.render.selected = try assignEditRowIndex(of: .cli(.claude), in: env.ctrl)
      return { env.palette.render.onActivate() }
    }

    // 4. モデル選択（自由入力保存）
    try verifyRoleCorruption(subdir: "role-corrupt-picker", expectedList: .assignments) { env in
      try writeRole(at: env.repoDir.appendingPathComponent(".orbe/roles/r4.md"))
      try env.ctx.configStore.setRoleAssignment(
        HarnessRoleAssignment(kind: .claude, model: nil), for: "r4", scope: .global)
      env.ctrl.reloadCatalog()
      env.palette.rebuildFromSubpalette(refocus: false)
      env.palette.render.onTapSegment(1)
      env.palette.render.selected = try assignListRowIndex(of: "r4", in: env.ctrl)
      env.palette.render.onActivate()
      env.palette.render.selected = try assignEditRowIndex(of: .model, in: env.ctrl)
      env.palette.render.onActivate()
      env.palette.render.query = "custom-model"
      env.palette.render.onQueryChange()
      return { env.palette.render.onActivate() }
    }
  }

  func verifyRoleCorruption(
    subdir: String,
    expectedList: HarnessRolesSubpaletteController.ListTab,
    expectedCatalogRow: HarnessRoleRows.CatalogRowKind? = nil,
    prepare: (RoleCorruptionEnv) throws -> () -> Void
  ) throws {
    let fx = try openCorruptibleStore(subdir: subdir)
    defer { fx.store.close() }
    let repoDir = try makeDir("\(subdir)-repo", git: true)
    let ctx = makeContext(store: fx.store, dir: repoDir)
    let (palette, ctrl) = try openRoles(context: ctx)
    let trigger = try prepare(
      RoleCorruptionEnv(palette: palette, ctrl: ctrl, repoDir: repoDir, ctx: ctx))

    try corruptDatabase(at: fx.dbFile, raw: fx.raw)
    trigger()

    XCTAssertEqual(ctrl.page, .list(expectedList), "\(subdir): DB 破損で一覧面へ fail-closed 復帰")
    XCTAssertFalse(ctrl.catalog.full.isConfigAvailable)
    XCTAssertEqual(
      palette.harnessSession?.catalogSummary.summary?.isConfigAvailable, false,
      "\(subdir): 運転中 DB 破損が catalogSummary へ即同期される")
    XCTAssertNotNil(ctrl.overviewError)
    XCTAssertNil(ctrl.detailError)
    XCTAssertNil(ctrl.assignmentError)
    XCTAssertNil(ctrl.pickerError)
    XCTAssertNil(ctrl.pendingSelection, "\(subdir): 復帰後に pendingSelection が残留しない")
    XCTAssertEqual(palette.render.query, "", "一覧復帰時にモデル検索クエリもクリアされる")
    if let expectedCatalogRow {
      XCTAssertEqual(
        ctrl.catalogRows[palette.render.selected], expectedCatalogRow,
        "\(subdir): カタログ一覧の元の役割行へ選択復元する")
    }
    palette.render.onLeft()
    let roleIdx = try XCTUnwrap(palette.rootRowIndex(for: .subpalette(.harnessRoles)))
    let skillIdx = try XCTUnwrap(palette.rootRowIndex(for: .subpalette(.harnessSkills)))
    XCTAssertEqual(palette.render.rows[roleIdx].detail, "DB 利用不可", "\(subdir): root 役割行も DB 利用不可")
    XCTAssertEqual(palette.render.rows[skillIdx].detail, "DB 利用不可", "\(subdir): root スキル行も DB 利用不可")
  }

  /// 設定パレットからのスキル信頼・改ざん・取消および役割信頼・割り当て変更（グローバル／workspace 上書き・リセット）が
  /// 直後の `loadRuntime`・`previewRuntime`・`resolveRoleAssignment` へ即座に反映されることを検証する。
  func testCatalogTrustTamperRevokeAndRoleAssignmentReflectImmediatelyInRuntime() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let repoDir = try makeDir("e2e-runtime", git: true)
    let userRoot = try makeDir("e2e-runtime-user", git: false)
    let wsId = UUID()
    let skillDir = repoDir.appendingPathComponent(".orbe/skills/release", isDirectory: true)
    try writeSkill(at: skillDir, name: "release", desc: "release-desc", body: "release-v1")
    try writeRole(
      at: repoDir.appendingPathComponent(".orbe/roles/reviewer.md"),
      yaml: "description: rev-desc\nallowed-skills: [release]\n",
      body: "REVIEWER_ROLE_BODY")

    let ctx = makeContext(store: store, dir: repoDir, userRoot: userRoot, workspaceId: wsId)
    let palette = SettingsPaletteModel(
      values: ScopedSettingsValues(scope: .global, global: SettingsLayer()),
      fontNames: ["Menlo"], agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: .ja), harnessContext: ctx)

    func loadRuntimeNow() -> HarnessCatalogLoader.RuntimeLoadResult {
      HarnessCatalogLoader.loadRuntime(
        userRoot: userRoot, repositoryPath: repoDir.path,
        workspaceId: wsId, config: store.snapshot())
    }

    // 1. 初期は未信頼のため実行時カタログに一切現れない。
    XCTAssertTrue(loadRuntimeNow().runtime.skills.isEmpty)
    XCTAssertTrue(loadRuntimeNow().runtime.roles.isEmpty)

    // 2. スキル信頼付与 → 直後の loadRuntime / previewRuntime に即反映、1 バイト改ざんで再無効化、取消で除外。
    palette.openSubpalette(.harnessSkills)
    let skillCtrl = try XCTUnwrap(palette.activeSubpalette as? HarnessSkillsSubpaletteController)
    let relId = HarnessSkillIdentity(name: "release", source: .repository)
    palette.render.selected = try XCTUnwrap(skillCtrl.listRows.firstIndex(of: .skill(relId)))
    palette.render.onActivate()
    palette.render.onActivate()

    let afterTrust = loadRuntimeNow()
    XCTAssertEqual(afterTrust.runtime.skills.map(\.name), ["release"])
    let rootPreview = HarnessPromptComposer.previewRuntime(
      kind: .claude, target: .root, workspaceId: wsId, catalog: afterTrust, config: store.snapshot()
    )
    XCTAssertEqual(rootPreview.skillCount, 1)

    try writeSkill(at: skillDir, name: "release", desc: "release-desc", body: "release-v2!")
    XCTAssertTrue(loadRuntimeNow().runtime.skills.isEmpty, "改ざんで直後の loadRuntime から再無効化")

    palette.render.onLeft()
    palette.render.onLeft()
    palette.openSubpalette(.harnessSkills)
    let skillCtrl2 = try XCTUnwrap(palette.activeSubpalette as? HarnessSkillsSubpaletteController)
    palette.render.selected = try XCTUnwrap(skillCtrl2.listRows.firstIndex(of: .skill(relId)))
    palette.render.onActivate()
    palette.render.onActivate()
    XCTAssertEqual(loadRuntimeNow().runtime.skills.map(\.name), ["release"])
    palette.render.onDelete()
    XCTAssertTrue(loadRuntimeNow().runtime.skills.isEmpty, "信頼取消で直後の loadRuntime から即除外")

    // 3. 役割信頼付与＋グローバル／workspace 割り当て変更・リセット → loadRuntime / previewRuntime / resolve に即反映。
    try verifyRoleRuntimeReflection(
      palette: palette, store: store, wsId: wsId, load: loadRuntimeNow)
  }

  private func verifyRoleRuntimeReflection(
    palette: SettingsPaletteModel,
    store: HarnessConfigStore,
    wsId: UUID,
    load: () -> HarnessCatalogLoader.RuntimeLoadResult
  ) throws {
    palette.openSubpalette(.harnessRoles)
    let roleCtrl = try XCTUnwrap(palette.activeSubpalette as? HarnessRolesSubpaletteController)
    let revId = HarnessRoleIdentity(name: "reviewer", source: .repository)
    palette.render.selected = try catalogRowIndex(of: .role(revId), in: roleCtrl)
    palette.render.onActivate()
    palette.render.onActivate()  // 役割を信頼

    let loadedRole = load()
    XCTAssertEqual(loadedRole.runtime.roles.map(\.name), ["reviewer"])
    let rolePreview = HarnessPromptComposer.previewRuntime(
      kind: .claude, target: .role(revId), workspaceId: wsId,
      catalog: loadedRole, config: store.snapshot())
    XCTAssertNil(rolePreview.roleUnavailableReason)
    XCTAssertTrue(rolePreview.text.contains("REVIEWER_ROLE_BODY"))

    // 割り当て編集: グローバル claude + カスタムモデル → workspace codex 上書き → リセット。
    palette.render.onActivate()  // 割り当て編集へ
    palette.render.selected = try assignEditRowIndex(of: .cli(.claude), in: roleCtrl)
    palette.render.onActivate()
    palette.render.selected = try assignEditRowIndex(of: .model, in: roleCtrl)
    palette.render.onActivate()
    palette.render.query = "claude-opus-4-6"
    palette.render.onQueryChange()
    palette.render.onActivate()

    XCTAssertEqual(
      store.snapshot().resolveRoleAssignment(for: "reviewer", workspaceId: wsId).assignment,
      HarnessRoleAssignment(kind: .claude, model: "claude-opus-4-6"))

    XCTAssertTrue(palette.render.onTab())
    palette.render.selected = try assignEditRowIndex(of: .cli(.codex), in: roleCtrl)
    palette.render.onActivate()
    let overridden = store.snapshot().resolveRoleAssignment(for: "reviewer", workspaceId: wsId)
    XCTAssertEqual(overridden.assignment, HarnessRoleAssignment(kind: .codex, model: nil))
    XCTAssertEqual(overridden.source, .workspaceOverride(wsId))

    palette.render.onDelete()
    let reverted = store.snapshot().resolveRoleAssignment(for: "reviewer", workspaceId: wsId)
    XCTAssertEqual(
      reverted.assignment, HarnessRoleAssignment(kind: .claude, model: "claude-opus-4-6"))
    XCTAssertEqual(reverted.source, .global)
  }

  private func installAssignmentWriteTriggers(on raw: SQLiteDatabase, includeDelete: Bool) throws {
    try raw.exec(
      """
      CREATE TRIGGER block_assign_ins BEFORE INSERT ON global_role_assignments
      BEGIN SELECT RAISE(ABORT, 'assign-blocked'); END;
      CREATE TRIGGER block_assign_upd BEFORE UPDATE ON global_role_assignments
      BEGIN SELECT RAISE(ABORT, 'assign-blocked'); END;
      """)
    if includeDelete {
      try raw.exec(
        """
        CREATE TRIGGER block_assign_del BEFORE DELETE ON global_role_assignments
        BEGIN SELECT RAISE(ABORT, 'delete-blocked'); END;
        """)
    }
  }

  /// 非破損 SQLite 書込失敗（`RAISE(ABORT)` トリガー）で役割詳細・割り当て編集が現在面に留まり、
  /// 先頭 `failure: true` バナー挿入後も対象行の選択を維持（再試行で誤操作しない）してクリアされることを検証する。
  func testRoleDetailAndAssignmentNonCorruptWriteFailurePreservesSelectionAndClears() throws {
    let fx = try openCorruptibleStore(subdir: "role-trig-detail-assign")
    defer { fx.store.close() }
    let repoDir = try makeDir("role-trig-repo", git: true)
    try writeRole(at: repoDir.appendingPathComponent(".orbe/roles/reviewer.md"))
    try fx.store.setRoleAssignment(
      HarnessRoleAssignment(kind: .claude, model: "m-keep"), for: "reviewer", scope: .global)
    try fx.raw.exec(
      """
      CREATE TRIGGER block_role_trust BEFORE INSERT ON repository_trust
      BEGIN SELECT RAISE(ABORT, 'trust-blocked'); END;
      """)
    try installAssignmentWriteTriggers(on: fx.raw, includeDelete: true)

    let (palette, ctrl) = try openRoles(context: makeContext(store: fx.store, dir: repoDir))
    let revId = HarnessRoleIdentity(name: "reviewer", source: .repository)

    // 1. 役割詳細: 非破損失敗で .detail に留まり detailError 表示、一覧復帰でクリア。
    palette.render.selected = try catalogRowIndex(of: .role(revId), in: ctrl)
    palette.render.onActivate()
    palette.render.onActivate()
    XCTAssertEqual(ctrl.page, .detail(revId))
    XCTAssertTrue(ctrl.catalog.full.isConfigAvailable && ctrl.detailError != nil)
    palette.render.onLeft()
    XCTAssertNil(ctrl.detailError, "一覧復帰で detailError をクリア")

    // 2. 割り当て編集: index 0 バナー挿入後も .cli(.codex) 選択を維持し、Enter 再試行で誤削除しない。
    palette.render.onTapSegment(1)
    palette.render.selected = try assignListRowIndex(of: "reviewer", in: ctrl)
    palette.render.onActivate()
    palette.render.selected = try assignEditRowIndex(of: .cli(.codex), in: ctrl)
    palette.render.onActivate()
    XCTAssertEqual(ctrl.page, .assignment(roleName: "reviewer", scopeTab: .global, returnTo: .list))
    XCTAssertTrue(ctrl.assignmentError != nil && ctrl.assignmentEditRows.first == .banner)
    XCTAssertEqual(palette.render.rows.first?.failure, true)
    XCTAssertEqual(ctrl.assignmentEditRows[palette.render.selected], .cli(.codex))
    palette.render.onActivate()
    XCTAssertEqual(
      fx.store.roleAssignment(for: "reviewer", scope: .global),
      HarnessRoleAssignment(kind: .claude, model: "m-keep"))

    try fx.raw.exec("DROP TRIGGER block_assign_ins; DROP TRIGGER block_assign_upd;")
    palette.render.onActivate()
    XCTAssertNil(ctrl.assignmentError)
    XCTAssertEqual(
      fx.store.roleAssignment(for: "reviewer", scope: .global),
      HarnessRoleAssignment(kind: .codex, model: nil))

    palette.render.selected = try assignEditRowIndex(of: .inheritOrReset, in: ctrl)
    palette.render.onActivate()
    XCTAssertNotNil(ctrl.assignmentError)
    XCTAssertEqual(ctrl.assignmentEditRows[palette.render.selected], .inheritOrReset)
    XCTAssertTrue(palette.render.onTab())
    XCTAssertNil(ctrl.assignmentError, "スコープタブ切替で assignmentError をクリア")
    XCTAssertTrue(palette.render.onBacktab())
    palette.render.onDelete()
    XCTAssertNotNil(ctrl.assignmentError)
    palette.render.onEscape()
    XCTAssertNil(ctrl.assignmentError, "離脱で assignmentError をクリア")
  }

  /// モデル選択面の非破損 SQLite 書込失敗で先頭 `failure: true` バナー挿入後も対象行選択・クエリを維持し、
  /// そのまま `Enter` 再試行しても別モデルが誤保存されず、入力変更・離脱でクリアされることを検証する。
  func testRoleModelPickerNonCorruptWriteFailurePreservesSelectionQueryAndClears() throws {
    let fx = try openCorruptibleStore(subdir: "role-trig-picker")
    defer { fx.store.close() }
    let repoDir = try makeDir("role-trig-picker-repo", git: true)
    try writeRole(at: repoDir.appendingPathComponent(".orbe/roles/builder.md"))
    try fx.store.setRoleAssignment(
      HarnessRoleAssignment(kind: .claude, model: nil), for: "builder", scope: .global)
    try installAssignmentWriteTriggers(on: fx.raw, includeDelete: false)

    let cached = HarnessModelChoice(
      configId: "model", currentValue: "model-a",
      options: [
        HarnessACPSelectOption(value: "model-a", name: "Model A"),
        HarnessACPSelectOption(value: "model-b", name: "Model B"),
      ])
    let (palette, ctrl) = try openRoles(
      context: makeContext(
        store: fx.store, dir: repoDir,
        resolveModelOptions: cachedModelResolver(cached, for: .claude)))

    palette.render.onTapSegment(1)
    palette.render.selected = try assignListRowIndex(of: "builder", in: ctrl)
    palette.render.onActivate()
    palette.render.selected = try assignEditRowIndex(of: .model, in: ctrl)
    palette.render.onActivate()

    // 1. 2 件目 model-b で失敗 → index 0 バナー挿入後も model-b を維持し model-a を誤保存しない。
    palette.render.selected = try XCTUnwrap(
      ctrl.modelPickerRows.firstIndex(of: .option("model-b")))
    palette.render.onActivate()
    XCTAssertEqual(
      ctrl.page,
      .assignmentModelPicker(roleName: "builder", scopeTab: .global, kind: .claude, returnTo: .list)
    )
    XCTAssertTrue(ctrl.pickerError != nil && ctrl.modelPickerRows.first == .banner)
    XCTAssertEqual(palette.render.rows.first?.failure, true)
    XCTAssertEqual(ctrl.modelPickerRows[palette.render.selected], .option("model-b"))

    try fx.raw.exec("DROP TRIGGER block_assign_ins; DROP TRIGGER block_assign_upd;")
    palette.render.onActivate()
    XCTAssertEqual(fx.store.roleAssignment(for: "builder", scope: .global)?.model, "model-b")

    // 2. 自由入力保存失敗でクエリ・選択を維持し、入力変更・Esc 離脱で pickerError をクリア。
    try installAssignmentWriteTriggers(on: fx.raw, includeDelete: false)
    palette.render.selected = try assignEditRowIndex(of: .model, in: ctrl)
    palette.render.onActivate()
    palette.render.query = "custom-keep"
    palette.render.onQueryChange()
    palette.render.onActivate()
    XCTAssertTrue(ctrl.pickerError != nil && palette.render.query == "custom-keep")
    XCTAssertEqual(ctrl.modelPickerRows[palette.render.selected], .createCustom("custom-keep"))
    palette.render.query = "custom-next"
    palette.render.onQueryChange()
    XCTAssertNil(ctrl.pickerError, "入力変更で pickerError をクリア")
    palette.render.onActivate()
    XCTAssertNotNil(ctrl.pickerError)
    palette.render.onEscape()
    XCTAssertTrue(ctrl.pickerError == nil && palette.render.query.isEmpty)
  }
}
