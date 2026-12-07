import Foundation
import XCTest

@testable import Orbe

/// `HarnessCatalogRuntimeView` の層別 `RejectionIndex`・両層／片層不完全文言・
/// `sourceChangedReason` の `.user` 3 分岐と `.repository` 分岐を守る。
extension HarnessCatalogResolverTests {
  /// 反対層の未信頼・不完全を誤報せず、自層不完全・両層不完全・保留継続・
  /// `sourceChangedReason` の `.user` 3 分岐（不正／有効上書き／不在・層不完全）を正しく出し分ける。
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
      unavailableReason(
        rt.resolveRoleForResume(.init(name: "missing", source: .repository), callerRole: nil)),
      "リポジトリ層の役割「missing」はリポジトリ層の読み込みが不完全なため利用できません。")
    XCTAssertEqual(
      unavailableReason(rt.resolveRoleForResume(workerUser, callerRole: leadRepo)),
      "ユーザー層の役割「worker」は、リポジトリ定義が未信頼のため保留中であり継続できません。")
    XCTAssertEqual(
      unavailableReason(rt.resolveRoleForResume(workerRepo, callerRole: nil)),
      "リポジトリ層の役割「worker」は未信頼のため利用できません。ユーザー層定義への切り替えは禁止されています。")

    assertIncompleteLayerPhrases(repoIncompleteRuntime: rt)
    assertUserSourceChangedThreeBranches(workerUser: workerUser)
  }

  private func assertIncompleteLayerPhrases(repoIncompleteRuntime: HarnessCatalogRuntimeView) {
    XCTAssertEqual(
      repoIncompleteRuntime.resolveRoleForStart(name: "missing", skillName: nil, callerRole: nil),
      .roleUnavailable(reason: "役割「missing」はリポジトリ層の読み込みが不完全なため利用できません。"))

    let userOnlyIncomplete = HarnessCatalogResolver.resolve(
      input: .init(userSkillsIncomplete: true), config: .emptyAvailable
    ).runtime
    XCTAssertEqual(
      userOnlyIncomplete.resolveSkill(name: "missing", callerRole: nil),
      .unavailable(reason: "スキル「missing」はユーザー層の読み込みが不完全なため利用できません。"))

    let bothIncomplete = HarnessCatalogResolver.resolve(
      input: .init(
        userSkillsIncomplete: true,
        userRolesIncomplete: true,
        repositorySkillsIncomplete: true,
        repositoryRolesIncomplete: true),
      config: .emptyAvailable
    ).runtime
    XCTAssertEqual(
      bothIncomplete.resolveSkill(name: "missing", callerRole: nil),
      .unavailable(reason: "スキル「missing」はリポジトリ層とユーザー層の読み込みが不完全なため利用できません。"))
    XCTAssertEqual(
      bothIncomplete.resolveRoleForStart(name: "missing", skillName: nil, callerRole: nil),
      .roleUnavailable(reason: "役割「missing」はリポジトリ層とユーザー層の読み込みが不完全なため利用できません。"))
  }

  private func assertUserSourceChangedThreeBranches(workerUser: HarnessRoleIdentity) {
    let trustedRepo = [rawRole("worker", source: .repository, digest: Self.d1)]
    let trustWorker = config(trust: [.init(kind: .role, name: "worker", digest: Self.d1)])

    // 1. ユーザー定義 .invalid + リポジトリ信頼済み
    let badUserRole = HarnessRawRoleEntry(
      name: "worker", source: .user, filePath: "/tmp/u.md",
      description: nil, body: nil, allowedSkills: [], allowedRoles: [],
      digestSHA256: nil, diagnostics: [.error(.invalidSyntax, "bad")])
    let invalidUser = HarnessCatalogResolver.resolve(
      input: .init(
        repositoryTarget: Self.repoTarget, userRoles: [badUserRole], repositoryRoles: trustedRepo),
      config: trustWorker
    ).runtime
    XCTAssertEqual(
      unavailableReason(invalidUser.resolveRoleForResume(workerUser, callerRole: nil)),
      "ユーザー層の役割「worker」は定義が不正なため利用できません。信頼済みリポジトリ定義で上書きされています。")

    // 2. ユーザー定義 .valid（overridesUser == true）+ リポジトリ信頼済み
    let validUser = HarnessCatalogResolver.resolve(
      input: .init(
        repositoryTarget: Self.repoTarget,
        userRoles: [rawRole("worker", source: .user)],
        repositoryRoles: trustedRepo),
      config: trustWorker
    ).runtime
    XCTAssertEqual(
      unavailableReason(validUser.resolveRoleForResume(workerUser, callerRole: nil)),
      "役割「worker」は信頼済みリポジトリ定義で上書きされたため継続できません。")

    // 3a. ユーザー定義不在 + リポジトリ信頼済み（「上書き」と誤報しない）
    let absentUser = HarnessCatalogResolver.resolve(
      input: .init(repositoryTarget: Self.repoTarget, repositoryRoles: trustedRepo),
      config: trustWorker
    ).runtime
    XCTAssertEqual(
      unavailableReason(absentUser.resolveRoleForResume(workerUser, callerRole: nil)),
      "ユーザー層の役割「worker」が見つかりません。リポジトリ層定義への切り替えは禁止されています。")

    // 3b. ユーザー層不完全（userRolesIncomplete == true）+ リポジトリ信頼済み
    let incompleteUser = HarnessCatalogResolver.resolve(
      input: .init(
        repositoryTarget: Self.repoTarget,
        repositoryRoles: trustedRepo,
        userRolesIncomplete: true),
      config: trustWorker
    ).runtime
    XCTAssertEqual(
      unavailableReason(incompleteUser.resolveRoleForResume(workerUser, callerRole: nil)),
      "ユーザー層の役割「worker」はユーザー層の読み込みが不完全なため利用できません。リポジトリ層定義への切り替えは禁止されています。")
  }
}
