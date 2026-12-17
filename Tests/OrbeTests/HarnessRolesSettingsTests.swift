import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 設定パレット「役割」サブパレット（2 タブ一覧・詳細・不在信頼・固定行割り当て編集）の
/// 信頼制御（TOCTOU 保護）・参照保留・割り当て 2 セクション・CLI 切替時モデル自動リセット・
/// 明示リセット・`→` キー境界を守る。
///
/// 壊れると何が起きるか: 未信頼役割の改ざんを見逃して誤信頼する、別 CLI 切替時に旧 CLI のモデル ID が
/// 残って起動失敗する、カタログ外の保存済み割り当てを解除できなくなる、または DB 利用不可時に
/// 割り当て行が誤操作可能になる。
@MainActor
final class HarnessRolesSettingsTests: OrbeTestCase {
  func makeDir(_ name: String, git: Bool) throws -> URL {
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

  func writeSkill(at dir: URL, name: String, desc: String = "desc", body: String = "body") throws {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try Data("---\nname: \(name)\ndescription: \(desc)\n---\n\(body)\n".utf8)
      .write(to: dir.appendingPathComponent("SKILL.md"))
  }

  func writeRole(at file: URL, yaml: String = "description: role\n", body: String = "body") throws {
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("---\n\(yaml)---\n\(body)\n".utf8).write(to: file)
  }

  func makeContext(
    store: HarnessConfigStore,
    dir: URL?,
    userRoot: URL? = nil,
    workspaceId: UUID = UUID(),
    resolveModelOptions:
      @escaping (HarnessAgentKind) -> HarnessModelCatalogResolvedOptions = { _ in .empty }
  ) -> HarnessSettingsContext {
    let target = dir.flatMap { HarnessRepositoryTarget.resolve(path: $0.path) }
    let resolvedUserRoot =
      userRoot
      ?? TestScratch.caseDir.appendingPathComponent(
        "role-user-\(UUID().uuidString)", isDirectory: true)
    return HarnessSettingsContext(
      configStore: store,
      workspaceId: workspaceId,
      workspaceName: "orbe-ws",
      workspaceRootPath: dir?.path ?? "",
      tabCwd: dir?.path,
      repositoryTarget: target,
      userRoot: resolvedUserRoot,
      scheduleDebounce: { _, _ in {} },
      copyToClipboard: { _ in },
      resolveModelOptions: resolveModelOptions)
  }

  func cachedModelResolver(
    _ choice: HarnessModelChoice, for target: HarnessAgentKind
  ) -> (HarnessAgentKind) -> HarnessModelCatalogResolvedOptions {
    let resolved = HarnessModelCatalogResolvedOptions(
      source: .cached, options: HarnessModelCatalog.sanitizeOptions(from: choice))
    return { kind in kind == target ? resolved : .empty }
  }

  func openRoles(
    context: HarnessSettingsContext,
    language: Language = .ja
  ) throws -> (SettingsPaletteModel, HarnessRolesSubpaletteController) {
    let palette = SettingsPaletteModel(
      values: ScopedSettingsValues(scope: .global, global: SettingsLayer()),
      fontNames: ["Menlo"],
      agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: language),
      harnessContext: context)
    palette.openSubpalette(.harnessRoles)
    let ctrl = try XCTUnwrap(palette.activeSubpalette as? HarnessRolesSubpaletteController)
    return (palette, ctrl)
  }

  func catalogRowIndex(
    of kind: HarnessRoleRows.CatalogRowKind,
    in ctrl: HarnessRolesSubpaletteController,
    file: StaticString = #filePath,
    line: UInt = #line
  ) throws -> Int {
    try XCTUnwrap(
      ctrl.catalogRows.firstIndex(of: kind), "行 \(kind) が見つからない", file: file, line: line)
  }

  func assignListRowIndex(
    of roleName: String,
    in ctrl: HarnessRolesSubpaletteController,
    file: StaticString = #filePath,
    line: UInt = #line
  ) throws -> Int {
    try XCTUnwrap(
      ctrl.assignmentListRows.firstIndex(of: .roleName(roleName)),
      "割り当て行 \(roleName) が見つからない", file: file, line: line)
  }

  func assignEditRowIndex(
    of kind: HarnessRoleAssignmentRows.AssignmentEditRowKind,
    in ctrl: HarnessRolesSubpaletteController,
    file: StaticString = #filePath,
    line: UInt = #line
  ) throws -> Int {
    try XCTUnwrap(
      ctrl.assignmentEditRows.firstIndex(of: kind), "編集行 \(kind) が見つからない", file: file, line: line)
  }

  /// 2 タブ切替・役割詳細での TOCTOU 固定ダイジェスト信頼・`Enter`/`→`/`⌫` 責務分離・
  /// 不在信頼取消・不正名役割の割り当て抑止・DB 不可 fail-closed と保留理由 5 種の表示を検証する。
  func testRoleTwoTabsDetailTrustTOCTOUAbsentRevokeAndHoldReasons() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let repoDir = try makeDir("role-tabs", git: true)
    let userRoot = try makeDir("role-tabs-user", git: false)
    let repoFile = repoDir.appendingPathComponent(".orbe/roles/reviewer.md")
    try writeRole(at: repoFile, yaml: "description: 初期説明\u{200B}\n", body: "初期本文")
    try writeRole(at: repoDir.appendingPathComponent(".orbe/roles/BadName.md"))
    try writeRole(at: userRoot.appendingPathComponent("roles/gone.md"))

    let ctx = makeContext(store: store, dir: repoDir, userRoot: userRoot)
    let scope = try XCTUnwrap(ctx.repositoryTarget?.scope)
    try store.setTrust(
      scope: scope, kind: .role, name: "gone", digestSHA256: String(repeating: "a", count: 64))

    let (palette, ctrl) = try openRoles(context: ctx)
    XCTAssertEqual(palette.render.segments[0].indicator, .dirty, "未信頼/不正役割で .dirty 表示")
    XCTAssertEqual(palette.render.segments[1].indicator, .none)
    XCTAssertTrue(palette.render.onTab())
    XCTAssertEqual(ctrl.page, .list(.assignments))
    XCTAssertTrue(palette.render.onBacktab())
    XCTAssertEqual(ctrl.page, .list(.catalog))

    // 未信頼役割詳細: 改ざん後に Enter でプレビュー時点の固定ダイジェストを記録（TOCTOU 保護）。
    let revId = HarnessRoleIdentity(name: "reviewer", source: .repository)
    let previewSha = try XCTUnwrap(
      ctrl.catalog.full.roles.first { $0.identity == revId }?.digestSHA256)
    palette.render.selected = try catalogRowIndex(of: .role(revId), in: ctrl)
    palette.render.onActivate()
    XCTAssertEqual(ctrl.page, .detail(revId))
    XCTAssertTrue(palette.render.onRight(), "未信頼でも有効名なら → で割り当て編集へ潜れる")
    XCTAssertEqual(
      ctrl.page, .assignment(roleName: "reviewer", scopeTab: .global, returnTo: .detail(revId)))
    palette.render.onEscape()
    XCTAssertEqual(ctrl.page, .detail(revId))

    try writeRole(at: repoFile, yaml: "description: 改ざん\u{200B}後\n", body: "改ざん後本文")
    palette.render.onActivate()
    XCTAssertEqual(store.trustedDigest(scope: scope, kind: .role, name: "reviewer"), previewSha)
    XCTAssertEqual(
      ctrl.catalog.full.roles.first { $0.identity == revId }?.untrustedReason, .digestChanged)

    // 再 Enter で最新を信頼 → 信頼済み時の Enter は割り当て編集へ移り、戻って ⌫ で信頼取消。
    palette.render.onActivate()
    palette.render.onActivate()
    XCTAssertEqual(
      ctrl.page, .assignment(roleName: "reviewer", scopeTab: .global, returnTo: .detail(revId)))
    palette.render.onLeft()
    palette.render.onDelete()
    XCTAssertNil(store.trustedDigest(scope: scope, kind: .role, name: "reviewer"))
    palette.render.onLeft()

    // 不正名役割は割り当て編集不可、不在信頼は ⌫ 取消で一覧復帰。
    let badId = HarnessRoleIdentity(name: "BadName", source: .repository)
    palette.render.selected = try catalogRowIndex(of: .role(badId), in: ctrl)
    palette.render.onActivate()
    XCTAssertFalse(palette.render.onRight(), "不正名役割では → で割り当て編集へ移れない")
    palette.render.onLeft()

    palette.render.selected = try catalogRowIndex(of: .absentTrust("gone"), in: ctrl)
    palette.render.onActivate()
    palette.render.onDelete()
    XCTAssertNil(store.trustedDigest(scope: scope, kind: .role, name: "gone"))
    XCTAssertEqual(ctrl.page, .list(.catalog))

    verifyRoleDetailModelFailClosedAndHoldReasons(entry: try XCTUnwrap(ctrl.roleEntry(for: revId)))
  }

  private func verifyRoleDetailModelFailClosedAndHoldReasons(entry: HarnessRoleCatalogEntry) {
    let blocked = HarnessRoleDetailModel(
      entry: entry, trustedDigest: String(repeating: "d", count: 64),
      isConfigAvailable: false, errorMessage: nil)
    XCTAssertTrue(blocked.isRepoBlockedByDb)
    XCTAssertNil(blocked.loadedDigest)
    XCTAssertNil(blocked.trustedDigest)
    XCTAssertFalse(blocked.canTrust)
    XCTAssertFalse(blocked.canRevoke)
    XCTAssertFalse(blocked.canEditAssignment)

    let open = HarnessRoleDetailModel(
      entry: entry, trustedDigest: nil, isConfigAvailable: true, errorMessage: nil)
    XCTAssertEqual(open.descriptionDisplay?.hasHiddenCharacters, true, "description 側の不可視文字も検知する")

    let l10n = LocalizationStore(language: .ja)
    let reasons: [HarnessReferenceHoldReason] = [
      .untrustedRepositoryEntry, .invalidRepositoryEntry, .invalidUserEntry,
      .layerUnavailable(.repository), .layerUnavailable(.user),
    ]
    let labels = reasons.map { HarnessCatalogPresentation.holdReasonLabel($0, l10n: l10n) }
    XCTAssertEqual(Set(labels).count, reasons.count, "全 5 種の保留理由が重複なくローカライズされる")
  }

  /// `割り当て` タブの 2 セクション（現在カタログ［`skippedRepositoryRoles` 含む・不正名除外］＋
  /// カタログ外保存済み）、不完全読込注記、および DB 利用不可時の非活性遮断を検証する。
  func testRoleAssignmentsListSectionsIncludeSkippedExcludeInvalidAndShowIncompleteNote() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let repoDir = try makeDir("role-assign-list", git: true)
    let wsId = UUID()
    let otherWsId = UUID()
    try store.setRoleAssignment(
      HarnessRoleAssignment(kind: .claude, model: "m1"), for: "outside-global", scope: .global)
    try store.setRoleAssignment(
      HarnessRoleAssignment(kind: .codex, model: nil), for: "outside-ws", scope: .workspace(wsId))
    try store.setRoleAssignment(
      HarnessRoleAssignment(kind: .agy, model: nil), for: "other-ws-only",
      scope: .workspace(otherWsId))
    try store.setRoleAssignment(
      HarnessRoleAssignment(kind: .claude, model: nil), for: "skipped-role", scope: .global)

    let target = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: repoDir.path))
    let ctx = makeContext(store: store, dir: repoDir, workspaceId: wsId)
    let l10n = LocalizationStore(language: .ja)
    let full = HarnessCatalogFullView(
      repositoryTarget: target, isConfigAvailable: true, configUnavailableReason: nil,
      skills: [],
      roles: [
        makeSyntheticRoleEntry(name: "alpha"),
        makeSyntheticRoleEntry(name: "Invalid_Name"),
      ],
      skippedRepositoryRoles: ["skipped-role"],
      layerDiagnostics: [],
      userSkillsIncomplete: false, userRolesIncomplete: false,
      repositorySkillsIncomplete: false, repositoryRolesIncomplete: false,
      repositoryRolesContentIncomplete: true)

    let built = HarnessRoleRows.buildAssignmentsList(
      full: full, configSnapshot: store.snapshot(), context: ctx, overviewError: nil, l10n: l10n)
    XCTAssertEqual(built.kinds.first, .banner, "repositoryRolesContentIncomplete 時に不完全注記が出る")
    XCTAssertTrue(
      built.items[0].label.contains("不完全"), "不完全注記バナー文言を表示")
    XCTAssertEqual(
      built.kinds,
      [
        .banner,
        .sectionHeader, .roleName("alpha"), .roleName("skipped-role"),
        .sectionHeader, .roleName("outside-global"), .roleName("outside-ws"),
      ],
      "現在カタログ（skipped 含む・不正名除外）とカタログ外（現 WS/global のみ）の 2 セクションに分離")

    // DB 利用不可時は全役割行が enabled == false かつタップ・Enter 不可（onTapRow で選択も動かない）。
    let refused = HarnessConfigStore(opening: .refused("locked"))
    try writeRole(at: repoDir.appendingPathComponent(".orbe/roles/alpha.md"))
    let (refusedPalette, refusedCtrl) = try openRoles(
      context: makeContext(store: refused, dir: repoDir, workspaceId: wsId))
    refusedPalette.render.onTapSegment(1)
    let idx = try assignListRowIndex(of: "alpha", in: refusedCtrl)
    let selectedBefore = refusedPalette.render.selected
    XCTAssertNotEqual(selectedBefore, idx)
    XCTAssertFalse(refusedPalette.render.rows[idx].enabled, "DB 不可時は割り当て行を非活性化")
    refusedPalette.render.onTapRow(idx)
    XCTAssertEqual(refusedPalette.render.selected, selectedBefore, "非活性行タップで選択も動かさない")
    XCTAssertEqual(refusedCtrl.page, .list(.assignments), "非活性カスタム行タップは遮断される")
  }

  /// 割り当て編集面のグローバル / workspace 切替・別 CLI 切替時 `model = nil` 自動リセット・
  /// 同一 CLI 再選択のモデル保持・先頭継承／明示リセット行（クリック/`Enter`/`⌫`）・`→` のモデル行限定を検証する。
  func testRoleAssignmentEditScopeCliModelResetExplicitResetAndRightArrowGuard() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let repoDir = try makeDir("role-assign-edit", git: true)
    let wsId = UUID()
    try store.setRoleAssignment(
      HarnessRoleAssignment(kind: .claude, model: "claude-opus-4-6"),
      for: "ext-role", scope: .global)
    let ctx = makeContext(store: store, dir: repoDir, workspaceId: wsId)
    let (palette, ctrl) = try openRoles(context: ctx)

    palette.render.onTapSegment(1)
    palette.render.selected = try assignListRowIndex(of: "ext-role", in: ctrl)
    palette.render.onActivate()
    XCTAssertEqual(
      ctrl.page, .assignment(roleName: "ext-role", scopeTab: .global, returnTo: .list))
    XCTAssertEqual(palette.render.segments[0].indicator, .saved)
    XCTAssertEqual(palette.render.segments[1].indicator, .none)

    // 1. 同一 CLI 再選択はモデルを維持、別 CLI 切替は model = nil へ自動リセット。
    palette.render.selected = try assignEditRowIndex(of: .cli(.claude), in: ctrl)
    XCTAssertFalse(palette.render.onRight(), "CLI 行では → がモデル選択へ潜らない")
    palette.render.onActivate()
    XCTAssertEqual(
      store.roleAssignment(for: "ext-role", scope: .global),
      HarnessRoleAssignment(kind: .claude, model: "claude-opus-4-6"), "同一 CLI 再選択は no-op")

    palette.render.selected = try assignEditRowIndex(of: .cli(.codex), in: ctrl)
    palette.render.onActivate()
    XCTAssertEqual(
      store.roleAssignment(for: "ext-role", scope: .global),
      HarnessRoleAssignment(kind: .codex, model: nil), "別 CLI 切替時は model = nil へ初期化")

    // 2. モデル行でのみ → がモデル選択面へ潜る。
    palette.render.selected = try assignEditRowIndex(of: .model, in: ctrl)
    XCTAssertTrue(palette.render.onRight(), "モデル行では → でモデル選択面へ遷移")
    XCTAssertEqual(
      ctrl.page,
      .assignmentModelPicker(
        roleName: "ext-role", scopeTab: .global, kind: .codex, returnTo: .list))
    palette.render.onEscape()

    // 3. workspace タブで未上書き時の継承行 Enter/⌫ は no-op、上書き後はタップ/⌫ でリセット。
    XCTAssertTrue(palette.render.onTab())
    let inheritIdx = try assignEditRowIndex(of: .inheritOrReset, in: ctrl)
    XCTAssertFalse(ctrl.assignmentEditRows.contains(.model), "未上書きスコープにはモデル行を出さない")
    palette.render.selected = inheritIdx
    palette.render.onActivate()
    palette.render.onDelete()
    XCTAssertNil(store.roleAssignment(for: "ext-role", scope: .workspace(wsId)))

    palette.render.selected = try assignEditRowIndex(of: .cli(.agy), in: ctrl)
    palette.render.onActivate()
    XCTAssertEqual(
      store.roleAssignment(for: "ext-role", scope: .workspace(wsId)),
      HarnessRoleAssignment(kind: .agy, model: nil))
    XCTAssertEqual(palette.render.segments[1].indicator, .saved)

    palette.render.onTapRow(try assignEditRowIndex(of: .inheritOrReset, in: ctrl))
    XCTAssertNil(
      store.roleAssignment(for: "ext-role", scope: .workspace(wsId)),
      "先頭リセット行タップで workspace 上書きを解除")

    // 4. グローバルタブで ⌫ リセットし親継承へ戻す。
    XCTAssertTrue(palette.render.onBacktab())
    palette.render.onDelete()
    XCTAssertNil(store.roleAssignment(for: "ext-role", scope: .global))
    XCTAssertFalse(ctrl.assignmentEditRows.contains(.model))
  }

  private func makeSyntheticRoleEntry(name: String) -> HarnessRoleCatalogEntry {
    HarnessRoleCatalogEntry(
      identity: HarnessRoleIdentity(name: name, source: .repository),
      filePath: "/tmp/\(name).md", description: "desc", body: "body",
      allowedSkillNames: [], allowedRoleNames: [], digestSHA256: String(repeating: "b", count: 64),
      trustState: .trusted, untrustedReason: nil, validity: .valid, diagnostics: [],
      isActive: true, canTrust: false, overrideStatus: .none,
      resolvedSkills: [], heldSkills: [], resolvedRoles: [], heldRoles: [],
      assignmentResolution: HarnessResolvedRoleAssignment(
        assignment: nil, source: .inherited, globalAssignment: nil, workspaceOverride: nil))
  }
}
