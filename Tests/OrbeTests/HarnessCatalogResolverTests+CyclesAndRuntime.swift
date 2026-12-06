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
    XCTAssertFalse(
      isAvailable(
        userOnly.resolveSkill(
          name: "ok-skill", callerRole: .init(name: "lead", source: .repository))))
    if case .roleUnavailable = userOnly.resolveRoleForStart(
      name: "held-role", skillName: nil, callerRole: leadUser)
    {
    } else {
      XCTFail("保留中役割の起動は拒否")
    }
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
        rawRole("lead", source: .user, skills: ["ok-skill"], roles: ["worker", "held-role"]),
        rawRole("worker", source: .user, skills: ["ok-skill"]),
      ],
      repositorySkills: [rawSkill("held-skill", source: .repository, digest: Self.d1)],
      repositoryRoles: [
        rawRole(
          "worker", source: .repository, skills: ["ok-skill", "held-skill"], digest: Self.d1),
        rawRole("held-role", source: .repository, digest: Self.d1),
      ])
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
