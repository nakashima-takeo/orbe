import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `loadFullCatalog` の不正パス時不完全フラグ一致、`HarnessCatalogEntryBadge.classify` の
/// 診断起因 `.unreadable`/`.invalid` 分離、および `HarnessCatalogPresentation.absentTrustNames` を守る。
extension HarnessCatalogSettingsSummaryTests {
  /// `repositoryTarget == nil` の不正リポジトリパス（相対パス）時に `loadFullCatalog` が
  /// `repository*Incomplete == true` と `.root` 層診断を立て、リポジトリ定義を参照する
  /// 正常なユーザー層役割を未知参照の不正と誤診せず実行時（`loadRuntime`）と一致させる。
  func testLoadFullCatalogMatchesRuntimeIncompleteFlagsWhenRepositoryPathInvalid() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let userRoot = try makeDir("invalid-path-user", git: false)
    try writeRole(
      at: userRoot.appendingPathComponent("roles/delegator.md"),
      yaml: "description: delegates\nallowed-skills: [repo-only-skill]\n",
      body: "body")

    let invalidCtx = makeContext(
      store: store, dir: nil, userRoot: userRoot,
      workspaceRootPath: "relative/not-absolute",
      tabCwd: "relative/not-absolute")
    XCTAssertNil(invalidCtx.repositoryTarget, "前提: 相対パスでは repositoryTarget が未解決")

    let snapshot = store.snapshot()
    let loaded = invalidCtx.loadFullCatalog(config: snapshot)
    let runtimeLoaded = HarnessCatalogLoader.loadRuntime(
      userRoot: userRoot, repositoryPath: "relative/not-absolute",
      workspaceId: invalidCtx.workspaceId, config: snapshot)

    XCTAssertTrue(loaded.full.repositorySkillsIncomplete)
    XCTAssertTrue(loaded.full.repositoryRolesIncomplete)
    XCTAssertTrue(
      loaded.full.layerDiagnostics.contains {
        $0.source == .repository && $0.kind == .root
      }, "不正パスによる .root 層診断が立つ")
    XCTAssertEqual(loaded.runtime, runtimeLoaded.runtime, "実行時 loadRuntime と完全一致")

    let role = try XCTUnwrap(
      loaded.full.roles.first {
        $0.identity == HarnessRoleIdentity(name: "delegator", source: .user)
      })
    XCTAssertEqual(role.validity, .valid, "不完全リポジトリ層のため未知参照の不正と誤診しない")
    XCTAssertEqual(
      role.heldSkills,
      [HarnessHeldReference(name: "repo-only-skill", reason: .layerUnavailable(.repository))])
  }

  private func seedBadgeCatalogFixture(
    repoDir: URL, userRoot: URL, store: HarnessConfigStore
  ) throws -> (target: HarnessRepositoryTarget, unreadableDir: URL) {
    let unreadableDir = repoDir.appendingPathComponent(".orbe/skills/no-perm", isDirectory: true)
    try writeSkill(at: unreadableDir, name: "no-perm")
    chmod(unreadableDir.path, 0o000)

    let missingDir = repoDir.appendingPathComponent(".orbe/skills/empty-dir", isDirectory: true)
    try FileManager.default.createDirectory(at: missingDir, withIntermediateDirectories: true)
    try writeSkill(at: repoDir.appendingPathComponent(".orbe/skills/model"), name: "model")
    let outside = TestScratch.caseDir.appendingPathComponent("outside-skill-\(UUID().uuidString)")
    try writeSkill(at: outside, name: "escaped")
    try FileManager.default.createSymbolicLink(
      atPath: repoDir.appendingPathComponent(".orbe/skills/escaped").path,
      withDestinationPath: outside.path)

    try writeSkill(at: userRoot.appendingPathComponent("skills/over"), name: "over")
    try writeSkill(at: repoDir.appendingPathComponent(".orbe/skills/over"), name: "over")
    try writeSkill(at: repoDir.appendingPathComponent(".orbe/skills/changed"), name: "changed")
    let target = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: repoDir.path))
    let first = HarnessCatalogLoader.load(
      userRoot: userRoot, repositoryTarget: target, workspaceId: nil, config: store.snapshot())
    let overDigest = try XCTUnwrap(
      first.full.skills.first {
        $0.identity == HarnessSkillIdentity(name: "over", source: .repository)
      }?.digestSHA256)
    try store.setTrust(scope: target.scope, kind: .skill, name: "over", digestSHA256: overDigest)
    try store.setTrust(
      scope: target.scope, kind: .skill, name: "changed",
      digestSHA256: String(repeating: "f", count: 64))
    return (target, unreadableDir)
  }

  /// `HarnessCatalogEntryBadge.classify` が `.digestUnavailable` のうち `.permissionDenied` /
  /// `.unreadable` のみを `.unreadable` とし、構造・規約エラー（`SKILL.md` 欠落・予約名 `model`・
  /// symlink 脱出・混合診断）を `.invalid` に分類することを実ファイル読込と境界ケースで検証する。
  func testEntryBadgeClassifiesUnreadableSeparatelyFromStructuralInvalid() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let repoDir = try makeDir("badge-repo", git: true)
    let userRoot = try makeDir("badge-user", git: false)
    let seeded = try seedBadgeCatalogFixture(repoDir: repoDir, userRoot: userRoot, store: store)
    defer { chmod(seeded.unreadableDir.path, 0o755) }

    let full = HarnessCatalogLoader.load(
      userRoot: userRoot, repositoryTarget: seeded.target,
      workspaceId: nil, config: store.snapshot()
    ).full
    func badge(_ name: String, _ source: HarnessRoleSource = .repository) throws
      -> HarnessCatalogEntryBadge
    {
      let entry = try XCTUnwrap(
        full.skills.first { $0.identity == HarnessSkillIdentity(name: name, source: source) })
      return HarnessCatalogEntryBadge.classify(skill: entry, isConfigAvailable: true)
    }

    XCTAssertEqual(try badge("no-perm"), .unreadable, "権限拒否のみは .unreadable")
    XCTAssertEqual(try badge("empty-dir"), .invalid, "SKILL.md 欠落は .invalid")
    XCTAssertEqual(try badge("model"), .invalid, "予約名 model は .invalid")
    XCTAssertEqual(try badge("escaped"), .invalid, "symlink 脱出は .invalid")
    XCTAssertEqual(try badge("changed"), .changed)
    XCTAssertEqual(try badge("over", .repository), .activeOverriding)
    XCTAssertEqual(try badge("over", .user), .overridden)

    let repoOver = try XCTUnwrap(
      full.skills.first { $0.identity == HarnessSkillIdentity(name: "over", source: .repository) })
    XCTAssertEqual(
      HarnessCatalogEntryBadge.classify(skill: repoOver, isConfigAvailable: false), .dbUnavailable)

    let mixed = HarnessSkillCatalogEntry(
      identity: HarnessSkillIdentity(name: "mixed", source: .repository),
      directoryPath: "/tmp/mixed", filePath: "/tmp/mixed/SKILL.md",
      description: nil, body: nil, digestSHA256: nil,
      trustState: .untrusted, untrustedReason: .digestUnavailable, validity: .invalid,
      diagnostics: [.error(.unreadable, "unreadable"), .error(.fileTooLarge, "too large")],
      isActive: false, canTrust: false, overrideStatus: .none)
    XCTAssertEqual(
      HarnessCatalogEntryBadge.classify(skill: mixed, isConfigAvailable: true), .invalid,
      "読込不能以外の診断が混ざる場合は .invalid に分類する")
  }

  /// 不在信頼記録（`absentTrustNames`）が同名ユーザー層定義が残っていても削除済みリポジトリ定義を露出し、
  /// `skippedRepository*` を除外し、`repository*Incomplete == true` や DB 不可では空を返すことを検証する。
  func testAbsentTrustNamesHandleUserLayerOverlapSkippedAndIncomplete() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let repoDir = try makeDir("absent-repo", git: true)
    let target = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: repoDir.path))
    let dummySha = String(repeating: "a", count: 64)

    for name in ["still-in-repo", "deleted-with-user", "skipped-by-budget", "deleted-only"] {
      try store.setTrust(scope: target.scope, kind: .skill, name: name, digestSHA256: dummySha)
      try store.setTrust(scope: target.scope, kind: .role, name: name, digestSHA256: dummySha)
    }
    let config = store.snapshot()

    let skillEntries: [HarnessSkillCatalogEntry] = [
      makeSkillEntry(name: "still-in-repo", source: .repository),
      makeSkillEntry(name: "deleted-with-user", source: .user),
    ]
    let roleEntries: [HarnessRoleCatalogEntry] = [
      makeRoleEntry(name: "still-in-repo", source: .repository),
      makeRoleEntry(name: "deleted-with-user", source: .user),
    ]
    let full = HarnessCatalogFullView(
      repositoryTarget: target, isConfigAvailable: true, configUnavailableReason: nil,
      skills: skillEntries, roles: roleEntries,
      skippedRepositorySkills: ["skipped-by-budget"],
      skippedRepositoryRoles: ["skipped-by-budget"],
      layerDiagnostics: [],
      userSkillsIncomplete: false, userRolesIncomplete: false,
      repositorySkillsIncomplete: false, repositoryRolesIncomplete: false)

    XCTAssertEqual(
      HarnessCatalogPresentation.absentTrustNames(kind: .skill, full: full, configSnapshot: config),
      ["deleted-only", "deleted-with-user"],
      "同名ユーザー層が残っていても削除済みリポジトリ信頼記録を露出し、skipped を除外する")
    XCTAssertEqual(
      HarnessCatalogPresentation.absentTrustNames(kind: .role, full: full, configSnapshot: config),
      ["deleted-only", "deleted-with-user"])

    let incompleteFull = HarnessCatalogFullView(
      repositoryTarget: target, isConfigAvailable: true, configUnavailableReason: nil,
      skills: skillEntries, roles: roleEntries,
      skippedRepositorySkills: [], skippedRepositoryRoles: [], layerDiagnostics: [],
      userSkillsIncomplete: false, userRolesIncomplete: false,
      repositorySkillsIncomplete: true, repositoryRolesIncomplete: true)
    XCTAssertTrue(
      HarnessCatalogPresentation.absentTrustNames(
        kind: .skill, full: incompleteFull, configSnapshot: config
      ).isEmpty, "repositorySkillsIncomplete == true では空を返す")
    XCTAssertTrue(
      HarnessCatalogPresentation.absentTrustNames(
        kind: .role, full: incompleteFull, configSnapshot: config
      ).isEmpty, "repositoryRolesIncomplete == true では空を返す")

    let dbOffFull = HarnessCatalogFullView(
      repositoryTarget: target, isConfigAvailable: false, configUnavailableReason: "locked",
      skills: skillEntries, roles: roleEntries, layerDiagnostics: [],
      userSkillsIncomplete: false, userRolesIncomplete: false,
      repositorySkillsIncomplete: false, repositoryRolesIncomplete: false)
    XCTAssertTrue(
      HarnessCatalogPresentation.absentTrustNames(
        kind: .skill, full: dbOffFull, configSnapshot: config
      ).isEmpty, "DB 利用不可では空を返す")
  }

  private func makeSkillEntry(
    name: String, source: HarnessRoleSource
  ) -> HarnessSkillCatalogEntry {
    HarnessSkillCatalogEntry(
      identity: HarnessSkillIdentity(name: name, source: source),
      directoryPath: "/tmp/\(name)", filePath: "/tmp/\(name)/SKILL.md",
      description: "desc", body: "body", digestSHA256: String(repeating: "b", count: 64),
      trustState: .trusted, untrustedReason: nil, validity: .valid, diagnostics: [],
      isActive: true, canTrust: false, overrideStatus: .none)
  }

  private func makeRoleEntry(
    name: String, source: HarnessRoleSource
  ) -> HarnessRoleCatalogEntry {
    HarnessRoleCatalogEntry(
      identity: HarnessRoleIdentity(name: name, source: source),
      filePath: "/tmp/\(name).md",
      description: "desc", body: "body", allowedSkillNames: [], allowedRoleNames: [],
      digestSHA256: String(repeating: "b", count: 64),
      trustState: .trusted, untrustedReason: nil, validity: .valid, diagnostics: [],
      isActive: true, canTrust: false, overrideStatus: .none,
      resolvedSkills: [], heldSkills: [], resolvedRoles: [], heldRoles: [],
      assignmentResolution: HarnessResolvedRoleAssignment(
        assignment: nil, source: .inherited, globalAssignment: nil, workspaceOverride: nil))
  }

  private func makeSyntheticFullView(
    target: HarnessRepositoryTarget?,
    isConfigAvailable: Bool = true,
    skippedSkills: [String] = [],
    skippedRoles: [String] = [],
    layerDiagnostics: [HarnessCatalogLayerDiagnostic] = [],
    skillsIncomplete: Bool = false,
    rolesIncomplete: Bool = false,
    skillsContentIncomplete: Bool = false,
    rolesContentIncomplete: Bool = false
  ) -> HarnessCatalogFullView {
    HarnessCatalogFullView(
      repositoryTarget: target, isConfigAvailable: isConfigAvailable,
      configUnavailableReason: isConfigAvailable ? nil : "locked",
      skills: [], roles: [],
      skippedRepositorySkills: skippedSkills, skippedRepositoryRoles: skippedRoles,
      layerDiagnostics: layerDiagnostics,
      userSkillsIncomplete: false, userRolesIncomplete: false,
      repositorySkillsIncomplete: skillsIncomplete, repositoryRolesIncomplete: rolesIncomplete,
      repositorySkillsContentIncomplete: skillsContentIncomplete,
      repositoryRolesContentIncomplete: rolesContentIncomplete)
  }

  /// `buildCatalogWarningItems` のスキル 64 MiB／役割 16 MiB・1 件／6 件＋英語単複形・
  /// `contentIncomplete` 重複抑止を合成 `HarnessCatalogFullView` で直接検証する。
  func testBuildCatalogWarningItemsCoversSizeLimitsPluralsAndContentIncompleteSuppression() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let repoDir = try makeDir("warn-limits", git: true)
    let target = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: repoDir.path))
    let ctx = makeContext(store: store, dir: repoDir)
    let ja = LocalizationStore(language: .ja)
    let en = LocalizationStore(language: .en)
    let six = ["s1", "s2", "s3", "s4", "s5", "s6"]

    let one = makeSyntheticFullView(
      target: target, skippedSkills: ["alpha"], skippedRoles: ["beta"],
      skillsContentIncomplete: true, rolesContentIncomplete: true)
    let skOneEn = HarnessCatalogPresentation.buildCatalogWarningItems(
      layerKind: .skills, full: one, context: ctx, overviewError: nil, l10n: en)
    XCTAssertEqual(
      skOneEn.map(\.label),
      ["1 untrusted repository skill was skipped due to the 64 MiB limit (alpha)."],
      "contentIncomplete でも skipped 非空なら汎用不完全行を抑止し単数形＋64 MiB を出す")
    let rlOneEn = HarnessCatalogPresentation.buildCatalogWarningItems(
      layerKind: .roles, full: one, context: ctx, overviewError: nil, l10n: en)
    XCTAssertEqual(
      rlOneEn.map(\.label),
      ["1 untrusted repository role was skipped due to the 16 MiB limit (beta)."],
      "役割層は 16 MiB（64 MiB 誤記なし）＋単数形")
    let rlOneJa = HarnessCatalogPresentation.buildCatalogWarningItems(
      layerKind: .roles, full: one, context: ctx, overviewError: nil, l10n: ja)
    XCTAssertTrue(rlOneJa[0].label.contains("16 MiB") && !rlOneJa[0].label.contains("64 MiB"))

    let many = makeSyntheticFullView(target: target, skippedSkills: six, skippedRoles: six)
    let skSixEn = HarnessCatalogPresentation.buildCatalogWarningItems(
      layerKind: .skills, full: many, context: ctx, overviewError: nil, l10n: en)
    XCTAssertEqual(
      skSixEn.map(\.label),
      [
        "6 untrusted repository skills were skipped due to the 64 MiB limit "
          + "(s1, s2, s3, s4, s5, +1 more)."
      ])
    let rlSixEn = HarnessCatalogPresentation.buildCatalogWarningItems(
      layerKind: .roles, full: many, context: ctx, overviewError: nil, l10n: en)
    XCTAssertEqual(
      rlSixEn.map(\.label),
      [
        "6 untrusted repository roles were skipped due to the 16 MiB limit "
          + "(s1, s2, s3, s4, s5, +1 more)."
      ])

    let contentOnly = makeSyntheticFullView(
      target: target, skillsContentIncomplete: true, rolesContentIncomplete: true)
    XCTAssertEqual(
      HarnessCatalogPresentation.buildCatalogWarningItems(
        layerKind: .skills, full: contentOnly, context: ctx, overviewError: nil, l10n: ja
      ).map(\.label), [ja.string(.settingsHarnessSkillIncomplete)])
    XCTAssertEqual(
      HarnessCatalogPresentation.buildCatalogWarningItems(
        layerKind: .roles, full: contentOnly, context: ctx, overviewError: nil, l10n: ja
      ).map(\.label), [ja.string(.settingsHarnessRoleIncomplete)])
  }

  /// `buildCatalogWarningItems` の層診断フィルタ＋`failure` 分離を直接検証する。
  func testBuildCatalogWarningItemsFiltersLayerDiagnosticsAndSeparatesFailures() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let ja = LocalizationStore(language: .ja)
    let diags: [HarnessCatalogLayerDiagnostic] = [
      HarnessCatalogLayerDiagnostic(
        source: .repository, kind: .root, path: "/repo",
        diagnostic: .error(.unreadable, "root-err")),
      HarnessCatalogLayerDiagnostic(
        source: .repository, kind: .skills, path: "/repo/.orbe/skills",
        diagnostic: HarnessCatalogDiagnostic(
          severity: .warning, code: .unreadable, message: "sk-warn")),
      HarnessCatalogLayerDiagnostic(
        source: .repository, kind: .roles, path: "/repo/.orbe/roles",
        diagnostic: .error(.permissionDenied, "rl-err")),
    ]
    let diagFull = makeSyntheticFullView(
      target: nil, isConfigAvailable: false, layerDiagnostics: diags)
    let unresolvedCtx = makeContext(store: store, dir: nil)
    let skItems = HarnessCatalogPresentation.buildCatalogWarningItems(
      layerKind: .skills, full: diagFull, context: unresolvedCtx,
      overviewError: "save-err", l10n: ja)
    XCTAssertEqual(skItems.map(\.failure), [true, true, false, true, false])
    XCTAssertTrue(skItems.contains { $0.label == "/repo: root-err" && $0.failure })
    XCTAssertTrue(skItems.contains { $0.label == "/repo/.orbe/skills: sk-warn" && !$0.failure })
    XCTAssertFalse(skItems.contains { $0.label.contains("rl-err") }, "役割層診断はスキルへ混ぜない")
    let rlItems = HarnessCatalogPresentation.buildCatalogWarningItems(
      layerKind: .roles, full: diagFull, context: unresolvedCtx, overviewError: nil, l10n: ja)
    XCTAssertTrue(rlItems.contains { $0.label == "/repo/.orbe/roles: rl-err" && $0.failure })
    XCTAssertFalse(rlItems.contains { $0.label.contains("sk-warn") }, "スキル層診断は役割へ混ぜない")
  }

  /// `formatSkippedNames`・`formatLayerDiagnostic`・`safeDisplayName`・空一覧行 3 種を直接検証する。
  func testFormatSkippedNamesLayerDiagnosticSafeDisplayNameAndEmptyRows() throws {
    let ja = LocalizationStore(language: .ja)
    let en = LocalizationStore(language: .en)
    XCTAssertEqual(
      HarnessCatalogPresentation.formatSkippedNames(["a\u{202E}b", "c"], l10n: ja), "ab, c")
    XCTAssertEqual(
      HarnessCatalogPresentation.formatSkippedNames(
        ["n1", "n2", "n3", "n4", "n5", "n6", "n7"], l10n: ja), "n1, n2, n3, n4, n5, 他 2 件")
    XCTAssertEqual(
      HarnessCatalogPresentation.formatSkippedNames(
        ["n1", "n2", "n3", "n4", "n5", "n6"], l10n: en), "n1, n2, n3, n4, n5, +1 more")
    let homeSub = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent(".orbe/skills").path
    let layerDiag = HarnessCatalogLayerDiagnostic(
      source: .user, kind: .skills, path: homeSub,
      diagnostic: .error(.unreadable, "bad\u{202E}\nmsg\u{0007}"))
    XCTAssertEqual(
      HarnessCatalogPresentation.formatLayerDiagnostic(layerDiag), "~/.orbe/skills: bad msg")
    XCTAssertEqual(HarnessCatalogPresentation.safeDisplayName("\u{202E}\u{0007}\n"), "-")
    XCTAssertEqual(
      HarnessCatalogPresentation.safeDisplayName(String(repeating: "a", count: 150)).count, 120)

    let store = HarnessConfigStore.open()
    defer { store.close() }
    let repoDir = try makeDir("empty-rows", git: true)
    let target = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: repoDir.path))
    let ctx = makeContext(store: store, dir: repoDir)
    let emptyFull = makeSyntheticFullView(target: target)
    let emptySkills = HarnessSkillRows.buildList(
      full: emptyFull, configSnapshot: store.snapshot(), context: ctx, overviewError: nil, l10n: ja)
    let emptyRoles = HarnessRoleRows.buildCatalogList(
      full: emptyFull, configSnapshot: store.snapshot(), context: ctx, overviewError: nil, l10n: ja)
    let emptyAssigns = HarnessRoleRows.buildAssignmentsList(
      full: emptyFull, configSnapshot: store.snapshot(), context: ctx, overviewError: nil, l10n: ja)
    XCTAssertEqual(emptySkills.kinds, [.empty])
    XCTAssertFalse(emptySkills.items[0].enabled)
    XCTAssertTrue(emptySkills.items[0].label.contains(".orbe/skills/"))
    XCTAssertEqual(emptyRoles.kinds, [.empty])
    XCTAssertFalse(emptyRoles.items[0].enabled)
    XCTAssertTrue(emptyRoles.items[0].label.contains(".orbe/roles/"))
    XCTAssertEqual(emptyAssigns.kinds, [.empty])
    XCTAssertFalse(emptyAssigns.items[0].enabled)
    XCTAssertEqual(emptyAssigns.items[0].label, ja.string(.settingsHarnessRoleAssignEmpty))
  }
}
