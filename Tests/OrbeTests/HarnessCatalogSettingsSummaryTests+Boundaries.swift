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
}
