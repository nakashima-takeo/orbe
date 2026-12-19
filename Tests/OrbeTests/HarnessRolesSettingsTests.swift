import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 設定パレット「役割」サブパレット（2 タブ一覧・詳細・不在信頼・役割の優先順の編集）の
/// 信頼制御（TOCTOU 保護）・参照保留・割り当て 2 セクション・優先順の追加・並べ替え・削除・
/// workspace 上書きの作成と解除・`→` キー境界を守る。
///
/// 壊れると何が起きるか: 未信頼役割の改ざんを見逃して誤信頼する、役割の優先順が保存先を取り違える、
/// カタログ外の保存済み優先順を解除できなくなる、または DB 利用不可時に割り当て行が誤操作可能になる。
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

  func assignRowIndex(
    of kind: HarnessFallbackPriorityRows.RowKind,
    in ctrl: HarnessRolesSubpaletteController,
    file: StaticString = #filePath,
    line: UInt = #line
  ) throws -> Int {
    try XCTUnwrap(
      ctrl.assignmentRows.firstIndex(of: kind), "編集行 \(kind) が見つからない", file: file, line: line)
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
      entry: entry, trustedDigest: String(repeating: "d", count: 64), priority: nil,
      isConfigAvailable: false, errorMessage: nil)
    XCTAssertTrue(blocked.isRepoBlockedByDb)
    XCTAssertNil(blocked.loadedDigest)
    XCTAssertNil(blocked.trustedDigest)
    XCTAssertFalse(blocked.canTrust)
    XCTAssertFalse(blocked.canRevoke)
    XCTAssertFalse(blocked.canEditAssignment)

    let open = HarnessRoleDetailModel(
      entry: entry, trustedDigest: nil, priority: nil, isConfigAvailable: true, errorMessage: nil)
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
    try store.setRoleFallbackPriority(
      [HarnessFallbackCandidate(kind: .claude, model: "m1")], for: "outside-global", scope: .global)
    try store.setRoleFallbackPriority(
      [HarnessFallbackCandidate(kind: .codex, model: "m2")], for: "outside-ws",
      scope: .workspace(wsId))
    try store.setRoleFallbackPriority(
      [HarnessFallbackCandidate(kind: .agy, model: "m3")], for: "other-ws-only",
      scope: .workspace(otherWsId))
    try store.setRoleFallbackPriority(
      [HarnessFallbackCandidate(kind: .claude, model: "m4")], for: "skipped-role", scope: .global)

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

  /// 役割の優先順の編集面: 共通ピッカーでの追加と置換、`⌥↓` の並べ替え、`⌫` の削除、`→` の候補行限定、
  /// workspace タブでの上書きの作成（グローバルのコピー）・空の上書き・上書きの解除を検証する。
  func testRolePriorityEditAddReorderRemoveAndWorkspaceOverride() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let repoDir = try makeDir("role-assign-edit", git: true)
    let wsId = UUID()
    let opus = HarnessFallbackCandidate(kind: .claude, model: "claude-opus-4-6")
    let gpt = HarnessFallbackCandidate(kind: .codex, model: "gpt-5.4")
    try store.setGlobalFallbackPriority([opus], scope: .global)
    try store.setRoleFallbackPriority([opus], for: "ext-role", scope: .global)
    let ctx = makeContext(store: store, dir: repoDir, workspaceId: wsId)
    let (palette, ctrl) = try openRoles(context: ctx)
    let globalChain = { store.snapshot().fallback.globalRoleChains["ext-role"] ?? [] }
    let workspaceChain = { store.snapshot().fallback.workspaceRoleChains[wsId]?["ext-role"] }

    palette.render.onTapSegment(1)
    palette.render.selected = try assignListRowIndex(of: "ext-role", in: ctrl)
    palette.render.onActivate()
    XCTAssertEqual(
      ctrl.page, .assignment(roleName: "ext-role", scopeTab: .global, returnTo: .list))
    XCTAssertEqual(palette.render.segments[0].indicator, .saved)
    XCTAssertEqual(palette.render.segments[1].indicator, .none)

    // 1. 追加行から共通ピッカーを開き、`<cli> <ID>` で候補外のモデルを追加する。
    palette.render.selected = try assignRowIndex(of: .add, in: ctrl)
    XCTAssertTrue(palette.render.onRight(), "追加行の → は共通ピッカーへ潜る")
    XCTAssertTrue(ctrl.isAssignmentPickerOpen)
    palette.render.query = "codex gpt-5.4"
    palette.render.onQueryChange()
    palette.render.onActivate()
    XCTAssertFalse(ctrl.isAssignmentPickerOpen, "確定でピッカーを閉じる")
    XCTAssertEqual(globalChain(), [opus, gpt])
    XCTAssertEqual(palette.render.selected, try assignRowIndex(of: .candidate(1), in: ctrl))

    // 2. ⌥↑ で並べ替え、候補行の → は置換ピッカーへ潜り Esc で一覧へ戻る。
    XCTAssertEqual(palette.render.onOptionUp?(), true)
    XCTAssertEqual(globalChain(), [gpt, opus])
    XCTAssertEqual(palette.render.selected, try assignRowIndex(of: .candidate(0), in: ctrl))
    XCTAssertTrue(palette.render.onRight(), "候補行では → で置換ピッカーへ潜る")
    XCTAssertTrue(ctrl.isAssignmentPickerOpen)
    palette.render.onEscape()
    XCTAssertFalse(ctrl.isAssignmentPickerOpen)
    XCTAssertEqual(
      ctrl.page, .assignment(roleName: "ext-role", scopeTab: .global, returnTo: .list),
      "ピッカーの Esc は編集面に留まる")

    // 3. workspace タブ: 未上書きは継承の情報行と上書きの作成行だけを出す。作成はグローバルのコピー。
    XCTAssertTrue(palette.render.onTab())
    XCTAssertEqual(ctrl.assignmentRows.compactMap { $0 }, [.info, .createOverride])
    palette.render.selected = try assignRowIndex(of: .createOverride, in: ctrl)
    palette.render.onActivate()
    XCTAssertEqual(workspaceChain(), [gpt, opus])
    XCTAssertEqual(palette.render.segments[1].indicator, .saved)

    // 4. workspace の候補を ⌫ で全部消すと空の上書き（全体の優先順を使う）として残る。
    palette.render.selected = try assignRowIndex(of: .candidate(0), in: ctrl)
    palette.render.onDelete()
    palette.render.selected = try assignRowIndex(of: .candidate(0), in: ctrl)
    palette.render.onDelete()
    XCTAssertEqual(workspaceChain(), [], "空リストは継承と区別した空の上書き")
    XCTAssertEqual(
      store.resolveRoleFallbackPriority(for: "ext-role", workspaceId: wsId).source,
      .inheritedGlobalFallback)
    XCTAssertEqual(globalChain(), [gpt, opus], "workspace の編集はグローバルを変えない")

    // 5. 上書きの解除でグローバルの役割の優先順の継承へ戻る。
    palette.render.onTapRow(try assignRowIndex(of: .clearOverride, in: ctrl))
    XCTAssertNil(workspaceChain())
    XCTAssertEqual(
      store.resolveRoleFallbackPriority(for: "ext-role", workspaceId: wsId).effectiveChain,
      [gpt, opus])
    XCTAssertEqual(ctrl.assignmentRows.compactMap { $0 }, [.info, .createOverride])
  }

  private func makeSyntheticRoleEntry(name: String) -> HarnessRoleCatalogEntry {
    HarnessRoleCatalogEntry(
      identity: HarnessRoleIdentity(name: name, source: .repository),
      filePath: "/tmp/\(name).md", description: "desc", body: "body",
      allowedSkillNames: [], allowedRoleNames: [], digestSHA256: String(repeating: "b", count: 64),
      trustState: .trusted, untrustedReason: nil, validity: .valid, diagnostics: [],
      isActive: true, canTrust: false, overrideStatus: .none,
      resolvedSkills: [], heldSkills: [], resolvedRoles: [], heldRoles: [])
  }
}
