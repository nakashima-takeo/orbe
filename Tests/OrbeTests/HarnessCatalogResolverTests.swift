import Foundation
import XCTest

@testable import Orbe

/// `HarnessCatalogResolver` の 4 段純関数解決（信頼状態・未知参照と不完全抑制・
/// 同名衝突と参照保留・反復 Tarjan SCC 循環検出・未信頼プレビュー・全件／実行 2 ビュー）を守る。
///
/// 壊れると何が起きるか: 未信頼または不正なリポジトリ定義が実行される、信頼済みリポジトリ役割が
/// 同名のユーザー定義へ暗黙フォールバックする、層跨ぎ循環で正常なユーザー定義が巻き添えになる、
/// または再開時に別層の同名役割へすり替わる。
final class HarnessCatalogResolverTests: OrbeTestCase {
  static let repoScope = HarnessRepositoryScope.directory("/tmp/repo")!
  static let repoTarget = HarnessRepositoryTarget(worktreeRoot: "/tmp/repo", scope: repoScope)
  static let d1 = String(repeating: "1", count: 64)
  static let d2 = String(repeating: "2", count: 64)
  static let t0 = Date(timeIntervalSince1970: 1_800_000_000)

  /// 信頼状態・未信頼理由・`canTrust`・`untrusted*Count` / `invalid*Count` 分離・プレビュー用本文保持を守る。
  func testTrustEvaluationCanTrustAndUntrustedReasons() {
    let input = HarnessRawCatalogInput(
      repositoryTarget: Self.repoTarget,
      userSkills: [rawSkill("u", source: .user, digest: nil)],
      repositorySkills: [
        rawSkill("trusted-ok", source: .repository, digest: Self.d1),
        rawSkill("new-ok", source: .repository, digest: Self.d1),
        rawSkill("changed-ok", source: .repository, digest: Self.d2),
        rawSkill("bad-repo", source: .repository, digest: Self.d1, invalid: true),
      ])
    let cfg = config(trust: [
      .init(kind: .skill, name: "trusted-ok", digest: Self.d1),
      .init(kind: .skill, name: "changed-ok", digest: Self.d1),
    ])
    let catalog = HarnessCatalogResolver.resolve(input: input, config: cfg)

    let byId = Dictionary(uniqueKeysWithValues: catalog.full.skills.map { ($0.identity, $0) })
    XCTAssertEqual(byId[.init(name: "u", source: .user)]?.trustState, .trusted)
    XCTAssertEqual(byId[.init(name: "trusted-ok", source: .repository)]?.isActive, true)
    XCTAssertEqual(byId[.init(name: "trusted-ok", source: .repository)]?.canTrust, false)
    XCTAssertEqual(byId[.init(name: "new-ok", source: .repository)]?.untrustedReason, .notRecorded)
    XCTAssertEqual(byId[.init(name: "new-ok", source: .repository)]?.canTrust, true)
    XCTAssertEqual(byId[.init(name: "new-ok", source: .repository)]?.body, "body-new-ok")
    XCTAssertEqual(
      byId[.init(name: "changed-ok", source: .repository)]?.untrustedReason, .digestChanged)
    XCTAssertEqual(byId[.init(name: "bad-repo", source: .repository)]?.canTrust, false)
    XCTAssertEqual(catalog.full.untrustedSkillCount, 2, "信頼操作待ち（canTrust）のみを数える")
    XCTAssertEqual(catalog.full.invalidSkillCount, 1, "不正な定義は invalidSkillCount へ分離する")

    let roleInput = HarnessRawCatalogInput(
      repositoryTarget: Self.repoTarget,
      repositoryRoles: [
        rawRole("r-wait", source: .repository, digest: Self.d1),
        HarnessRawRoleEntry(
          name: "r-nodigest-saved", source: .repository, filePath: "/tmp/r1.md",
          description: nil, body: nil, allowedSkills: [], allowedRoles: [],
          digestSHA256: nil, diagnostics: [.error(.unreadable, "io")]),
        HarnessRawRoleEntry(
          name: "r-nodigest-new", source: .repository, filePath: "/tmp/r2.md",
          description: nil, body: nil, allowedSkills: [], allowedRoles: [],
          digestSHA256: nil, diagnostics: [.error(.unreadable, "io")]),
      ])
    let roleCatalog = HarnessCatalogResolver.resolve(
      input: roleInput,
      config: config(trust: [.init(kind: .role, name: "r-nodigest-saved", digest: Self.d1)]))
    let rolesByName = Dictionary(uniqueKeysWithValues: roleCatalog.full.roles.map { ($0.name, $0) })
    XCTAssertEqual(rolesByName["r-nodigest-saved"]?.untrustedReason, .digestUnavailable)
    XCTAssertEqual(rolesByName["r-nodigest-new"]?.untrustedReason, .digestUnavailable)
    XCTAssertEqual(roleCatalog.full.untrustedRoleCount, 1)
    XCTAssertEqual(roleCatalog.full.invalidRoleCount, 2)

    let unavailable = HarnessCatalogResolver.resolve(
      input: input, config: .unavailable(reason: "locked"))
    let lockedEntry = unavailable.full.skills.first { $0.name == "trusted-ok" }
    XCTAssertEqual(lockedEntry?.trustState, .untrusted)
    XCTAssertEqual(lockedEntry?.untrustedReason, .storeUnavailable)
    XCTAssertEqual(lockedEntry?.canTrust, false)
    XCTAssertEqual(unavailable.runtime.skills.map(\.name), ["u"], "DB 不可でもユーザー層は有効")
  }

  /// 両層完全かつ両層不在の参照のみ役割を `.invalid` にし、片層でも不完全なら保留とする（スキル／役割独立）。
  func testUnknownReferenceValidityAndIndependentIncompleteSuppression() {
    let role = rawRole("lead", source: .user, skills: ["ghost-skill"], roles: ["ghost-role"])
    let complete = HarnessCatalogResolver.resolve(
      input: .init(userRoles: [role]), config: .emptyAvailable)
    let badLead = complete.full.roles[0]
    XCTAssertEqual(badLead.validity, .invalid)
    XCTAssertEqual(
      badLead.diagnostics.map(\.code),
      [.unknownSkillReference("ghost-skill"), .unknownRoleReference("ghost-role")])

    let skillsOnlyIncomplete = HarnessCatalogResolver.resolve(
      input: .init(userRoles: [role], repositorySkillsIncomplete: true), config: .emptyAvailable)
    XCTAssertEqual(
      skillsOnlyIncomplete.full.roles[0].diagnostics.map(\.code),
      [.unknownRoleReference("ghost-role")],
      "スキル側の不完全フラグは役割側の未知参照を抑制しない")

    let bothIncomplete = HarnessCatalogResolver.resolve(
      input: .init(
        userRoles: [role], userSkillsIncomplete: true, repositoryRolesIncomplete: true),
      config: .emptyAvailable)
    XCTAssertEqual(bothIncomplete.full.roles[0].validity, .valid)
    XCTAssertEqual(
      bothIncomplete.full.roles[0].heldSkills,
      [.init(name: "ghost-skill", reason: .layerUnavailable(.user))])
    XCTAssertEqual(
      bothIncomplete.full.roles[0].heldRoles,
      [.init(name: "ghost-role", reason: .layerUnavailable(.repository))])
  }

  /// 信頼済みリポジトリ役割が未信頼・不正・不完全な同名リポジトリ定義を参照しても、
  /// ユーザー層へ暗黙フォールバックせず保留とし、宣言一覧は `definition` に残す。
  func testRepositoryCallerNeverFallsBackToUserOnInactiveOrIncompleteRepoEntry() {
    let input = HarnessRawCatalogInput(
      repositoryTarget: Self.repoTarget,
      userSkills: [
        rawSkill("s-untrusted", source: .user, digest: nil),
        rawSkill("s-invalid", source: .user, digest: nil),
        rawSkill("s-user-only", source: .user, digest: nil),
        rawSkill("s-user-bad", source: .user, digest: nil, invalid: true),
      ],
      repositorySkills: [
        rawSkill("s-trusted", source: .repository, digest: Self.d1),
        rawSkill("s-untrusted", source: .repository, digest: Self.d1),
        rawSkill("s-invalid", source: .repository, digest: Self.d1, invalid: true),
      ],
      repositoryRoles: [
        rawRole(
          "repo-lead", source: .repository,
          skills: ["s-trusted", "s-untrusted", "s-invalid", "s-user-only", "s-user-bad"],
          digest: Self.d1)
      ])
    let cfg = config(trust: [
      .init(kind: .skill, name: "s-trusted", digest: Self.d1),
      .init(kind: .skill, name: "s-invalid", digest: Self.d1),
      .init(kind: .role, name: "repo-lead", digest: Self.d1),
    ])
    let catalog = HarnessCatalogResolver.resolve(input: input, config: cfg)
    let runtimeLead = catalog.runtime.rolesByName["repo-lead"]
    XCTAssertEqual(
      runtimeLead?.definition.allowedSkills,
      ["s-trusted", "s-untrusted", "s-invalid", "s-user-only", "s-user-bad"],
      "ツール公開契約のため宣言一覧は保留除外前のまま保持")
    XCTAssertEqual(
      runtimeLead?.resolvedSkills,
      [.init(name: "s-trusted", source: .repository), .init(name: "s-user-only", source: .user)])
    XCTAssertEqual(
      runtimeLead?.heldSkills,
      [
        .init(name: "s-untrusted", reason: .untrustedRepositoryEntry),
        .init(name: "s-invalid", reason: .invalidRepositoryEntry),
        .init(name: "s-user-bad", reason: .invalidUserEntry),
      ])

    let incompleteCatalog = HarnessCatalogResolver.resolve(
      input: .init(
        repositoryTarget: Self.repoTarget,
        userSkills: [rawSkill("s-user-only", source: .user, digest: nil)],
        repositoryRoles: [
          rawRole("repo-lead", source: .repository, skills: ["s-user-only"], digest: Self.d1)
        ],
        repositorySkillsIncomplete: true),
      config: config(trust: [.init(kind: .role, name: "repo-lead", digest: Self.d1)]))
    XCTAssertEqual(
      incompleteCatalog.runtime.rolesByName["repo-lead"]?.heldSkills,
      [.init(name: "s-user-only", reason: .layerUnavailable(.repository))],
      "repo 層不完全時は未発見スキルを user 層へフォールバックしない")
  }

  /// ユーザー層役割は未信頼・不正・不完全なリポジトリ定義に邪魔されず有効ユーザー定義を使い、
  /// 信頼済みリポジトリ定義のみへ切り替わる。`overrideStatus` とソート順も契約通り。
  func testUserCallerProtectionAndOverrideStatusOrdering() {
    let input = HarnessRawCatalogInput(
      repositoryTarget: Self.repoTarget,
      userSkills: [
        rawSkill("a-over", source: .user, digest: nil),
        rawSkill("b-cand", source: .user, digest: nil),
        rawSkill("c-both-bad", source: .user, digest: nil, invalid: true),
      ],
      userRoles: [
        rawRole(
          "u-lead", source: .user,
          skills: ["a-over", "b-cand", "c-both-bad", "d-repo-only"])
      ],
      repositorySkills: [
        rawSkill("a-over", source: .repository, digest: Self.d1),
        rawSkill("b-cand", source: .repository, digest: Self.d1),
        rawSkill("c-both-bad", source: .repository, digest: Self.d1, invalid: true),
        rawSkill("d-repo-only", source: .repository, digest: Self.d1),
      ],
      repositorySkillsIncomplete: true)
    let catalog = HarnessCatalogResolver.resolve(
      input: input, config: config(trust: [.init(kind: .skill, name: "a-over", digest: Self.d1)]))

    let uLead = catalog.runtime.rolesByName["u-lead"]
    XCTAssertEqual(
      uLead?.resolvedSkills,
      [.init(name: "a-over", source: .repository), .init(name: "b-cand", source: .user)])
    XCTAssertEqual(
      uLead?.heldSkills,
      [
        .init(name: "c-both-bad", reason: .invalidUserEntry),
        .init(name: "d-repo-only", reason: .untrustedRepositoryEntry),
      ])

    XCTAssertEqual(
      catalog.full.skills.map { "\($0.name):\($0.source.rawValue)" },
      [
        "a-over:repository", "a-over:user",
        "b-cand:repository", "b-cand:user",
        "c-both-bad:repository", "c-both-bad:user",
        "d-repo-only:repository",
      ],
      "full ビューは name 昇順、同名は repository 先・user 後")
    let statusByKey = Dictionary(
      uniqueKeysWithValues: catalog.full.skills.map {
        ("\($0.name):\($0.source.rawValue)", $0.overrideStatus)
      })
    XCTAssertEqual(statusByKey["a-over:repository"], .overridesUser)
    XCTAssertEqual(statusByKey["a-over:user"], .overriddenByRepository)
    XCTAssertEqual(statusByKey["b-cand:repository"], .overrideCandidate)
    XCTAssertEqual(statusByKey["b-cand:user"], .protectedFromCandidate)
    XCTAssertEqual(statusByKey["c-both-bad:repository"], .overrideCandidate)
    XCTAssertEqual(statusByKey["c-both-bad:user"], HarnessOverrideStatus.none)
    XCTAssertEqual(statusByKey["d-repo-only:repository"], HarnessOverrideStatus.none)
    XCTAssertEqual(catalog.runtime.skillsByName["a-over"]?.overridesUser, true)
    XCTAssertEqual(catalog.runtime.skillsByName["b-cand"]?.overridesUser, false)
  }

  func rawSkill(
    _ name: String,
    source: HarnessRoleSource,
    digest: String?,
    invalid: Bool = false
  ) -> HarnessRawSkillEntry {
    HarnessRawSkillEntry(
      name: name,
      source: source,
      directoryPath: "/tmp/\(source.rawValue)/skills/\(name)",
      filePath: "/tmp/\(source.rawValue)/skills/\(name)/SKILL.md",
      description: invalid ? nil : "desc-\(name)",
      body: invalid ? nil : "body-\(name)",
      digestSHA256: digest,
      diagnostics: invalid ? [.error(.invalidSyntax, "bad")] : [])
  }

  func rawRole(
    _ name: String,
    source: HarnessRoleSource,
    skills: [String] = [],
    roles: [String] = [],
    digest: String? = nil
  ) -> HarnessRawRoleEntry {
    HarnessRawRoleEntry(
      name: name,
      source: source,
      filePath: "/tmp/\(source.rawValue)/roles/\(name).md",
      description: "desc-\(name)",
      body: "prompt-\(name)",
      allowedSkills: skills,
      allowedRoles: roles,
      digestSHA256: digest,
      diagnostics: [])
  }

  struct TrustSeed {
    let kind: HarnessTrustTargetKind
    let name: String
    let digest: String
  }

  func config(trust: [TrustSeed] = []) -> HarnessConfigSnapshot {
    var records: [HarnessTrustKey: HarnessTrustRecord] = [:]
    for item in trust {
      let rec = HarnessTrustRecord(
        scope: Self.repoScope,
        kind: item.kind,
        name: item.name,
        digestSHA256: item.digest,
        trustedAt: Self.t0)
      records[rec.key] = rec
    }
    return HarnessConfigSnapshot(
      isAvailable: true,
      unavailableReason: nil,
      trustRecords: records,
      globalRoleAssignments: [:],
      workspaceRoleAssignments: [:])
  }
}

extension HarnessCatalogResolverTests {
  /// `skippedRepository*` の未読込候補は `full` 一覧と排他に生 UTF-8 バイト列昇順で公開され、
  /// `contentIncomplete` と解決用 `incomplete` を分離したまま `.untrustedRepositoryEntry` で保留する。
  func testSkippedRepositoryEntriesStayOutOfFullViewAndKeepContentIncompleteSeparate() {
    let input = HarnessRawCatalogInput(
      repositoryTarget: Self.repoTarget,
      userSkills: [
        rawSkill("s-both", source: .user, digest: nil),
        rawSkill("s-user-only", source: .user, digest: nil),
      ],
      userRoles: [
        rawRole("u-caller", source: .user, skills: ["s-skip"], roles: ["r-skip"])
      ],
      repositorySkills: [rawSkill("s-loaded", source: .repository, digest: Self.d1)],
      repositoryRoles: [
        rawRole(
          "r-caller", source: .repository,
          skills: ["s-skip", "s-user-only"], roles: ["r-skip"], digest: Self.d1)
      ],
      // "e\u{0301}" は UTF-8 先頭 0x65 < "f" 0x66（String.< では NFC U+00E9 > "f" と逆順）。
      // 読込済み同名 s-loaded / r-caller は skippedRepository* へ重複公開しない。
      skippedRepositorySkills: ["s-skip", "f", "s-both", "e\u{0301}", "s-loaded"],
      skippedRepositoryRoles: ["r-skip", "f", "e\u{0301}", "r-caller"],
      repositorySkillsContentIncomplete: true,
      repositoryRolesContentIncomplete: true)
    let cfg = config(trust: [.init(kind: .role, name: "r-caller", digest: Self.d1)])
    let catalog = HarnessCatalogResolver.resolve(input: input, config: cfg)
    let runtimeOnly = HarnessCatalogResolver.resolveRuntime(input: input, config: cfg)

    XCTAssertEqual(catalog.runtime, runtimeOnly)
    XCTAssertFalse(catalog.full.repositorySkillsIncomplete)
    XCTAssertFalse(catalog.full.repositoryRolesIncomplete)
    XCTAssertTrue(catalog.full.repositorySkillsContentIncomplete)
    XCTAssertTrue(catalog.full.repositoryRolesContentIncomplete)
    XCTAssertEqual(catalog.full.skippedRepositorySkills, ["e\u{0301}", "f", "s-both", "s-skip"])
    XCTAssertEqual(catalog.full.skippedRepositoryRoles, ["e\u{0301}", "f", "r-skip"])
    XCTAssertEqual(
      catalog.full.skills.map(\.identity),
      [
        .init(name: "s-both", source: .user),
        .init(name: "s-loaded", source: .repository),
        .init(name: "s-user-only", source: .user),
      ])
    XCTAssertEqual(
      catalog.full.skills.first { $0.name == "s-both" }?.overrideStatus, .protectedFromCandidate)
    XCTAssertFalse(catalog.full.roles.contains { $0.name == "r-skip" })

    assertSkippedRoleHolds(catalog.full)
    assertUnavailableSkippedAndIncompleteInvariant(input: input)
  }

  private func assertSkippedRoleHolds(_ full: HarnessCatalogFullView) {
    let fullRepoCaller = full.roles.first { $0.name == "r-caller" }
    XCTAssertEqual(fullRepoCaller?.validity, .valid)
    XCTAssertEqual(fullRepoCaller?.resolvedSkills, [.init(name: "s-user-only", source: .user)])
    XCTAssertEqual(
      fullRepoCaller?.heldSkills, [.init(name: "s-skip", reason: .untrustedRepositoryEntry)])
    XCTAssertEqual(
      fullRepoCaller?.heldRoles, [.init(name: "r-skip", reason: .untrustedRepositoryEntry)])
    let fullUserCaller = full.roles.first { $0.name == "u-caller" }
    XCTAssertEqual(fullUserCaller?.validity, .valid)
    XCTAssertEqual(
      fullUserCaller?.heldSkills, [.init(name: "s-skip", reason: .untrustedRepositoryEntry)])
    XCTAssertEqual(
      fullUserCaller?.heldRoles, [.init(name: "r-skip", reason: .untrustedRepositoryEntry)])
  }

  private func assertUnavailableSkippedAndIncompleteInvariant(input: HarnessRawCatalogInput) {
    let unavail = HarnessConfigSnapshot.unavailable(reason: "locked")
    let unavailCatalog = HarnessCatalogResolver.resolve(input: input, config: unavail)
    XCTAssertEqual(
      unavailCatalog.runtime, HarnessCatalogResolver.resolveRuntime(input: input, config: unavail))
    XCTAssertEqual(
      unavailCatalog.runtime.resolveSkill(name: "s-skip", callerRole: nil),
      .unavailable(
        reason: "リポジトリ層のスキル「s-skip」は設定データベースが利用不可のため未信頼扱いです。"))
    XCTAssertEqual(
      unavailCatalog.runtime.resolveRoleForResume(
        .init(name: "r-skip", source: .repository), callerRole: nil),
      .unavailable(
        reason: "リポジトリ層の役割「r-skip」は設定データベースが利用不可のため未信頼扱いです。"))

    let directFull = HarnessCatalogFullView(
      repositoryTarget: Self.repoTarget, isConfigAvailable: true, configUnavailableReason: nil,
      skills: [], roles: [], layerDiagnostics: [],
      userSkillsIncomplete: false, userRolesIncomplete: false,
      repositorySkillsIncomplete: true, repositoryRolesIncomplete: true,
      repositorySkillsContentIncomplete: false, repositoryRolesContentIncomplete: false)
    XCTAssertTrue(directFull.repositorySkillsContentIncomplete)
    XCTAssertTrue(directFull.repositoryRolesContentIncomplete)
  }
}
