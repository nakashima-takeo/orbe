import Foundation
import XCTest

@testable import Orbe

/// `HarnessCatalogResolver` の反復 Tarjan SCC 循環検出（自己ループ・混合循環のユーザー層保護・
/// 再反復・未信頼プレビュー警告）と `HarnessCatalogRuntimeView` の `(name, source)` 厳密解決を守る。
extension HarnessCatalogResolverTests {
  /// 自己ループは層・信頼状態を問わず即 `.invalid`、同一層循環は全員 `.invalid`、無関係ノードは生存する。
  func testSelfLoopAndSameLayerCycleInvalidateOnlyCycleMembers() {
    let input = HarnessRawCatalogInput(
      repositoryTarget: Self.repoTarget,
      userRoles: [
        rawRole("u1", source: .user, roles: ["u2"]),
        rawRole("u2", source: .user, roles: ["u1"]),
        rawRole("ok", source: .user),
      ],
      repositoryRoles: [
        rawRole("untrusted-self", source: .repository, roles: ["untrusted-self"], digest: Self.d1)
      ])
    let catalog = HarnessCatalogResolver.resolve(input: input, config: .emptyAvailable)

    let byName = Dictionary(uniqueKeysWithValues: catalog.full.roles.map { ($0.name, $0) })
    XCTAssertEqual(byName["untrusted-self"]?.validity, .invalid)
    XCTAssertEqual(byName["untrusted-self"]?.canTrust, false)
    XCTAssertTrue(
      byName["untrusted-self"]?.diagnostics.contains {
        $0.code == .roleCycle(["untrusted-self", "untrusted-self"])
      } == true)
    XCTAssertEqual(byName["u1"]?.validity, .invalid)
    XCTAssertEqual(byName["u2"]?.validity, .invalid)
    XCTAssertEqual(catalog.runtime.roles.map(\.name), ["ok"])
  }

  /// 層跨ぎ混合循環はリポジトリ側のみ不正化してユーザー層を保護し、
  /// 上書き解除で裏から露出した純ユーザー循環も再反復で確実に排除する。
  func testMixedCycleProtectsUserLayerAndReiteratesToCatchUncoveredUserCycle() {
    // 1. user A -> repo B(trusted) -> user A: repo B のみ落とされ user A は生存（held）。
    let mixed = HarnessCatalogResolver.resolve(
      input: .init(
        repositoryTarget: Self.repoTarget,
        userRoles: [rawRole("a", source: .user, roles: ["b"])],
        repositoryRoles: [rawRole("b", source: .repository, roles: ["a"], digest: Self.d1)]),
      config: config(trust: [.init(kind: .role, name: "b", digest: Self.d1)]))
    XCTAssertEqual(mixed.runtime.roles.map(\.name), ["a"], "ユーザー層を保護")
    XCTAssertEqual(
      mixed.runtime.rolesByName["a"]?.heldRoles,
      [.init(name: "b", reason: .invalidRepositoryEntry)])
    XCTAssertEqual(
      mixed.full.roles.first { $0.identity == .init(name: "b", source: .repository) }?.validity,
      .invalid)

    // 2. repo B(trusted) が落ちた結果、裏の user B -> user A が露出して純ユーザー循環になる。
    let uncovered = HarnessCatalogResolver.resolve(
      input: .init(
        repositoryTarget: Self.repoTarget,
        userRoles: [
          rawRole("a", source: .user, roles: ["b"]),
          rawRole("b", source: .user, roles: ["a"]),
        ],
        repositoryRoles: [rawRole("b", source: .repository, roles: ["a"], digest: Self.d1)]),
      config: config(trust: [.init(kind: .role, name: "b", digest: Self.d1)]))
    XCTAssertEqual(uncovered.runtime.roles, [], "2 周目の反復 SCC で露出した user 循環も排除")
  }

  /// 未信頼リポジトリ役割を含む仮循環は `.warning(.potentialRoleCycle)` のみ付け、
  /// `validity`・`canTrust`・保留・確定済み役割を汚さない。信頼した時点で `.error(.roleCycle)` へ変わる。
  func testPotentialCyclePreviewWarnsWithoutBlockingTrustUntilTrusted() {
    let input = HarnessRawCatalogInput(
      repositoryTarget: Self.repoTarget,
      userRoles: [rawRole("u", source: .user, roles: ["r"])],
      repositoryRoles: [rawRole("r", source: .repository, roles: ["u"], digest: Self.d1)])

    let before = HarnessCatalogResolver.resolve(input: input, config: .emptyAvailable)
    let uEntry = before.full.roles.first { $0.name == "u" }
    let rEntry = before.full.roles.first { $0.name == "r" }
    XCTAssertEqual(uEntry?.validity, .valid)
    XCTAssertEqual(uEntry?.diagnostics, [], "確定済み user 役割へは警告を付けない")
    XCTAssertEqual(uEntry?.heldRoles, [.init(name: "r", reason: .untrustedRepositoryEntry)])
    XCTAssertEqual(rEntry?.validity, .valid, "未信頼プレビューで invalid にしない")
    XCTAssertEqual(rEntry?.canTrust, true, "単体信頼を妨げない")
    XCTAssertEqual(rEntry?.diagnostics.map(\.severity), [.warning])
    if case .potentialRoleCycle = rEntry?.diagnostics.first?.code {
    } else {
      XCTFail("potentialRoleCycle 警告が必要: \(String(describing: rEntry?.diagnostics))")
    }

    let after = HarnessCatalogResolver.resolve(
      input: input, config: config(trust: [.init(kind: .role, name: "r", digest: Self.d1)]))
    XCTAssertEqual(after.runtime.roles.map(\.name), ["u"], "信頼後は repo 側のみ即座に排除")
    XCTAssertEqual(after.full.roles.first { $0.name == "r" }?.validity, .invalid)
  }

  /// 深い循環鎖（250 ノード）を反復 Tarjan SCC でスタック溢れなく排除する。
  func testDeepRoleCycleIsEliminatedIteratively() {
    let count = 250
    let roles = (0..<count).map { idx in
      rawRole("r\(idx)", source: .user, roles: ["r\((idx + 1) % count)"])
    }
    let catalog = HarnessCatalogResolver.resolve(
      input: .init(userRoles: roles), config: .emptyAvailable)
    XCTAssertEqual(catalog.runtime.roles, [])
    XCTAssertTrue(catalog.full.roles.allSatisfy { $0.validity == .invalid })
  }

  /// `RuntimeView` が `callerRole` の `(name, source)` 一致と非保留許可を強制し、
  /// 上書き・信頼取消・許可削除・保留での暗黙すり替えを拒否する。
  func testRuntimeViewEnforcesCallerAndResumeIdentityGuards() {
    let input = makeRuntimeGuardInput()
    let userOnly = HarnessCatalogResolver.resolve(input: input, config: .emptyAvailable).runtime
    let leadUser = HarnessRoleIdentity(name: "lead", source: .user)
    let workerUser = HarnessRoleIdentity(name: "worker", source: .user)
    let workerRepo = HarnessRoleIdentity(name: "worker", source: .repository)

    XCTAssertTrue(isAvailable(userOnly.resolveSkill(name: "ok-skill", callerRole: leadUser)))
    XCTAssertTrue(isAvailable(userOnly.resolveRoleForResume(workerUser, callerRole: leadUser)))
    XCTAssertFalse(isAvailable(userOnly.resolveSkill(name: "other-skill", callerRole: leadUser)))
    XCTAssertFalse(isAvailable(userOnly.resolveSkill(name: "held-skill", callerRole: leadUser)))
    let leadRepo = HarnessRoleIdentity(name: "lead", source: .repository)
    XCTAssertFalse(isAvailable(userOnly.resolveSkill(name: "ok-skill", callerRole: leadRepo)))
    XCTAssertFalse(isAvailable(userOnly.resolveRoleForResume(workerUser, callerRole: leadRepo)))
    assertRoleUnavailable(
      userOnly.resolveRoleForStart(name: "worker", skillName: nil, callerRole: leadRepo))
    assertRoleUnavailable(
      userOnly.resolveRoleForStart(name: "unlisted", skillName: nil, callerRole: leadUser))
    assertStartAvailable(
      userOnly.resolveRoleForStart(name: "worker", skillName: nil, callerRole: leadUser),
      role: workerUser, skill: nil)
    assertStartAvailable(
      userOnly.resolveRoleForStart(name: "worker", skillName: "ok-skill", callerRole: leadUser),
      role: workerUser, skill: "ok-skill")
    assertSkillUnavailable(
      userOnly.resolveRoleForStart(name: "worker", skillName: "other-skill", callerRole: leadUser))
    assertRoleUnavailable(
      userOnly.resolveRoleForStart(name: "held-role", skillName: nil, callerRole: leadUser))
    XCTAssertFalse(
      isAvailable(
        userOnly.resolveRoleForResume(
          .init(name: "held-role", source: .repository), callerRole: leadUser)),
      "保留中役割の継続は拒否")
    XCTAssertFalse(
      isAvailable(userOnly.resolveRoleForResume(workerRepo, callerRole: nil)),
      "repo 信頼取消後の user すり替え再開は拒否")

    let overridden = HarnessCatalogResolver.resolve(
      input: input,
      config: config(trust: [.init(kind: .role, name: "worker", digest: Self.d1)])
    ).runtime
    XCTAssertFalse(isAvailable(overridden.resolveRoleForResume(workerUser, callerRole: nil)))
    XCTAssertFalse(isAvailable(overridden.resolveRoleForResume(workerUser, callerRole: leadUser)))
    if case .skillUnavailable = overridden.resolveRoleForStart(
      name: "worker", skillName: "held-skill", callerRole: leadUser)
    {
    } else {
      XCTFail("起動対象子役割で保留中のスキル指定は skillUnavailable")
    }

    let revokedPerm = HarnessCatalogResolver.resolve(
      input: .init(userRoles: [rawRole("lead", source: .user), rawRole("worker", source: .user)]),
      config: .emptyAvailable
    ).runtime
    XCTAssertFalse(
      isAvailable(revokedPerm.resolveRoleForResume(workerUser, callerRole: leadUser)),
      "呼び出し元の allowed-roles から外れた役割の継続は拒否")
  }

  private func makeRuntimeGuardInput() -> HarnessRawCatalogInput {
    HarnessRawCatalogInput(
      repositoryTarget: Self.repoTarget,
      userSkills: [
        rawSkill("ok-skill", source: .user, digest: nil),
        rawSkill("other-skill", source: .user, digest: nil),
      ],
      userRoles: [
        rawRole(
          "lead", source: .user, skills: ["ok-skill", "held-skill"], roles: ["worker", "held-role"]),
        rawRole("worker", source: .user, skills: ["ok-skill"]),
        rawRole("unlisted", source: .user),
      ],
      repositorySkills: [rawSkill("held-skill", source: .repository, digest: Self.d1)],
      repositoryRoles: [
        rawRole(
          "worker", source: .repository, skills: ["ok-skill", "held-skill"], digest: Self.d1),
        rawRole("held-role", source: .repository, digest: Self.d1),
      ])
  }

  /// 層別 `RejectionIndex` が反対層の未信頼・不完全を誤報せず、保留継続と同名 2 層競合の理由を正しく出す。
  func testRuntimeViewIsolatesLayerReasonsAndFormatsSourceConflicts() {
    let leadRepo = HarnessRoleIdentity(name: "lead", source: .repository)
    let workerUser = HarnessRoleIdentity(name: "worker", source: .user)
    let workerRepo = HarnessRoleIdentity(name: "worker", source: .repository)
    let goneUser = HarnessRoleIdentity(name: "gone", source: .user)

    let rt = HarnessCatalogResolver.resolve(
      input: .init(
        repositoryTarget: Self.repoTarget,
        userRoles: [rawRole("worker", source: .user)],
        repositoryRoles: [
          rawRole("lead", source: .repository, roles: ["worker", "gone"], digest: Self.d1),
          rawRole("worker", source: .repository, digest: Self.d1),
          rawRole("gone", source: .repository, digest: Self.d1),
        ],
        repositoryRolesIncomplete: true),
      config: config(trust: [.init(kind: .role, name: "lead", digest: Self.d1)])
    ).runtime

    XCTAssertEqual(
      unavailableReason(rt.resolveRoleForResume(goneUser, callerRole: nil)),
      "ユーザー層の役割「gone」が見つかりません。", "反対層の未信頼・不完全を誤報しない")
    XCTAssertEqual(
      unavailableReason(rt.resolveRoleForResume(goneUser, callerRole: leadRepo)),
      "ユーザー層の役割「gone」が見つかりません。", "削除済みユーザー役割にリポジトリ未信頼を誤報しない")
    XCTAssertEqual(
      unavailableReason(rt.resolveRoleForResume(workerUser, callerRole: leadRepo)),
      "ユーザー層の役割「worker」は、リポジトリ定義が未信頼のため保留中であり継続できません。")
    let repoConflict = unavailableReason(rt.resolveRoleForResume(workerRepo, callerRole: nil))
    XCTAssertEqual(
      repoConflict,
      "リポジトリ層の役割「worker」は未信頼のため利用できません。ユーザー層定義への切り替えは禁止されています。")

    let badUserRole = HarnessRawRoleEntry(
      name: "worker", source: .user, filePath: "/tmp/u.md",
      description: nil, body: nil, allowedSkills: [], allowedRoles: [],
      digestSHA256: nil, diagnostics: [.error(.invalidSyntax, "bad")])
    let userOverridden = HarnessCatalogResolver.resolve(
      input: .init(
        repositoryTarget: Self.repoTarget,
        userRoles: [badUserRole],
        repositoryRoles: [rawRole("worker", source: .repository, digest: Self.d1)]),
      config: config(trust: [.init(kind: .role, name: "worker", digest: Self.d1)])
    ).runtime
    XCTAssertEqual(
      unavailableReason(userOverridden.resolveRoleForResume(workerUser, callerRole: nil)),
      "ユーザー層の役割「worker」は定義が不正なため利用できません。信頼済みリポジトリ定義で上書きされています。")
  }

  /// 診断上限（64 件）では `annotatePotentialCycles` が空き時のみ警告追記し、
  /// 64 件満杯でも `.error` 昇格・`validity` 反転しない一方、未知参照超過は `.invalid` 化する。
  func testDiagnosticCapKeepsPotentialCycleNonErrorAndCapsUnknownRefs() {
    let cap = HarnessFileConfinement.Limits.maxEntryDiagnostics
    let warn63 = (0..<(cap - 1)).map {
      HarnessCatalogDiagnostic.warning(
        .duplicateReference(key: "allowed-skills", name: "s\($0)"), "w")
    }
    let warn64 = warn63 + [.warning(.duplicateReference(key: "allowed-skills", name: "last"), "w")]
    let r63 = HarnessRawRoleEntry(
      name: "r63", source: .repository, filePath: "/tmp/r63.md",
      description: "d", body: "b", allowedSkills: [], allowedRoles: ["u63"],
      digestSHA256: Self.d1, diagnostics: warn63)
    let r64 = HarnessRawRoleEntry(
      name: "r64", source: .repository, filePath: "/tmp/r64.md",
      description: "d", body: "b", allowedSkills: [], allowedRoles: ["u64"],
      digestSHA256: Self.d1, diagnostics: warn64)
    let rUnknown = HarnessRawRoleEntry(
      name: "r-unk", source: .user, filePath: "/tmp/ru.md",
      description: "d", body: "b", allowedSkills: ["missing"], allowedRoles: [],
      digestSHA256: nil, diagnostics: warn64)

    let catalog = HarnessCatalogResolver.resolve(
      input: .init(
        repositoryTarget: Self.repoTarget,
        userRoles: [
          rawRole("u63", source: .user, roles: ["r63"]),
          rawRole("u64", source: .user, roles: ["r64"]),
          rUnknown,
        ],
        repositoryRoles: [r63, r64]),
      config: .emptyAvailable)
    let byName = Dictionary(uniqueKeysWithValues: catalog.full.roles.map { ($0.name, $0) })

    XCTAssertEqual(byName["r63"]?.validity, .valid)
    XCTAssertEqual(byName["r63"]?.canTrust, true)
    XCTAssertEqual(byName["r63"]?.diagnostics.count, cap)
    if case .potentialRoleCycle = byName["r63"]?.diagnostics.last?.code {
    } else {
      XCTFail("63 件時は 64 件目として potentialRoleCycle 警告を追記")
    }

    XCTAssertEqual(byName["r64"]?.validity, .valid, "64 件満杯でも予測循環で invalid 化しない")
    XCTAssertEqual(byName["r64"]?.canTrust, true)
    XCTAssertEqual(byName["r64"]?.diagnostics.count, cap)
    XCTAssertTrue(byName["r64"]?.diagnostics.allSatisfy { $0.severity == .warning } == true)

    XCTAssertEqual(byName["r-unk"]?.validity, .invalid)
    XCTAssertEqual(byName["r-unk"]?.diagnostics.count, cap)
    XCTAssertEqual(byName["r-unk"]?.diagnostics.last?.code, .diagnosticLimitExceeded)
  }

  /// 合体 SCC（`a <-> b` と `b <-> c`）で各ノードへ自身を含む最短単純閉路が報告される。
  func testMergedSCCReportsShortestCycleContainingEachNode() {
    let figure8 = [
      rawRole("a", source: .user, roles: ["b"]),
      rawRole("b", source: .user, roles: ["a", "c"]),
      rawRole("c", source: .user, roles: ["b"]),
    ]
    let active = HarnessCatalogResolver.resolve(
      input: .init(userRoles: figure8), config: .emptyAvailable)
    let activeByName = Dictionary(uniqueKeysWithValues: active.full.roles.map { ($0.name, $0) })
    XCTAssertEqual(activeByName["a"]?.diagnostics.first?.code, .roleCycle(["a", "b", "a"]))
    XCTAssertEqual(activeByName["b"]?.diagnostics.first?.code, .roleCycle(["a", "b", "a"]))
    XCTAssertEqual(activeByName["c"]?.diagnostics.first?.code, .roleCycle(["c", "b", "c"]))

    let repoFigure8 = [
      rawRole("a", source: .repository, roles: ["b"], digest: Self.d1),
      rawRole("b", source: .repository, roles: ["a", "c"], digest: Self.d1),
      rawRole("c", source: .repository, roles: ["b"], digest: Self.d1),
    ]
    let potential = HarnessCatalogResolver.resolve(
      input: .init(repositoryTarget: Self.repoTarget, repositoryRoles: repoFigure8),
      config: .emptyAvailable)
    let potByName = Dictionary(uniqueKeysWithValues: potential.full.roles.map { ($0.name, $0) })
    XCTAssertEqual(potByName["c"]?.diagnostics.first?.code, .potentialRoleCycle(["c", "b", "c"]))
  }

  private func assertStartAvailable(
    _ result: HarnessStartRoleResolution, role: HarnessRoleIdentity, skill: String?,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    guard case .available(let resolvedRole, let resolvedSkill) = result else {
      return XCTFail("available を期待: \(result)", file: file, line: line)
    }
    XCTAssertEqual(resolvedRole.identity, role, file: file, line: line)
    XCTAssertEqual(resolvedSkill?.name, skill, file: file, line: line)
  }

  private func assertRoleUnavailable(
    _ result: HarnessStartRoleResolution, file: StaticString = #filePath, line: UInt = #line
  ) {
    if case .roleUnavailable = result { return }
    XCTFail("roleUnavailable を期待: \(result)", file: file, line: line)
  }

  private func assertSkillUnavailable(
    _ result: HarnessStartRoleResolution, file: StaticString = #filePath, line: UInt = #line
  ) {
    if case .skillUnavailable = result { return }
    XCTFail("skillUnavailable を期待: \(result)", file: file, line: line)
  }

  private func unavailableReason(_ result: HarnessRoleResolution) -> String? {
    if case .unavailable(let reason) = result { return reason }
    return nil
  }

  private func isAvailable(_ result: HarnessSkillResolution) -> Bool {
    if case .available = result { return true }
    return false
  }

  private func isAvailable(_ result: HarnessRoleResolution) -> Bool {
    if case .available = result { return true }
    return false
  }
}
