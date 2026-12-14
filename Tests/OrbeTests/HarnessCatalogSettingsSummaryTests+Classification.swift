import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ユーザー層の読込不能分類（`chmod 000` → `.unreadable`）および一覧メタの「上書き候補」表示条件を守る。
extension HarnessCatalogSettingsSummaryTests {
  /// ユーザー層（`HomeFolder/{skills,roles}`）の `chmod 000` スキル／役割がリポジトリ層と同じ
  /// `.unreadable` に分類され、構造・規約エラーは `.invalid` に留まることを実ファイルで検証する。
  func testUserLayerPermissionDeniedSkillAndRoleClassifyAsUnreadable() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let repoDir = try makeDir("user-perm-repo", git: true)
    let userRoot = try makeDir("user-perm-home", git: false)
    let target = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: repoDir.path))

    let unreadableSkill = userRoot.appendingPathComponent("skills/no-perm-skill", isDirectory: true)
    try writeSkill(at: unreadableSkill, name: "no-perm-skill")
    chmod(unreadableSkill.path, 0o000)
    defer { chmod(unreadableSkill.path, 0o755) }

    let unreadableRole = userRoot.appendingPathComponent("roles/no-perm-role.md")
    try writeRole(at: unreadableRole)
    chmod(unreadableRole.path, 0o000)
    defer { chmod(unreadableRole.path, 0o644) }

    let emptySkillDir = userRoot.appendingPathComponent("skills/empty-user", isDirectory: true)
    try FileManager.default.createDirectory(at: emptySkillDir, withIntermediateDirectories: true)
    try writeRole(at: userRoot.appendingPathComponent("roles/BadUserName.md"))

    let full = HarnessCatalogLoader.load(
      userRoot: userRoot, repositoryTarget: target, workspaceId: nil, config: store.snapshot()
    ).full
    let skillNoPerm = try XCTUnwrap(
      full.skills.first {
        $0.identity == HarnessSkillIdentity(name: "no-perm-skill", source: .user)
      }
    )
    let roleNoPerm = try XCTUnwrap(
      full.roles.first { $0.identity == HarnessRoleIdentity(name: "no-perm-role", source: .user) })
    let skillEmpty = try XCTUnwrap(
      full.skills.first { $0.identity == HarnessSkillIdentity(name: "empty-user", source: .user) })
    let roleBad = try XCTUnwrap(
      full.roles.first { $0.identity == HarnessRoleIdentity(name: "BadUserName", source: .user) })

    XCTAssertEqual(
      HarnessCatalogEntryBadge.classify(skill: skillNoPerm, isConfigAvailable: true), .unreadable,
      "ユーザー層スキル chmod 000 は .unreadable")
    XCTAssertEqual(
      HarnessCatalogEntryBadge.classify(role: roleNoPerm, isConfigAvailable: true), .unreadable,
      "ユーザー層役割 chmod 000 は .unreadable")
    XCTAssertEqual(
      HarnessCatalogEntryBadge.classify(skill: skillEmpty, isConfigAvailable: true), .invalid)
    XCTAssertEqual(
      HarnessCatalogEntryBadge.classify(role: roleBad, isConfigAvailable: true), .invalid)
  }

  /// 一覧メタの「上書き候補」が未信頼・変更ありの信頼可能候補にのみ表示され、
  /// 不正・読込不能・DB 利用不可では同名ユーザー層があっても表示されないことを検証する。
  func testListMetaShowsOverrideCandidateOnlyForTrustableEntries() throws {
    let ja = LocalizationStore(language: .ja)
    let en = LocalizationStore(language: .en)

    for trustable: HarnessCatalogEntryBadge in [.untrusted, .changed] {
      XCTAssertTrue(
        HarnessCatalogPresentation.listMeta(
          source: .repository, badge: trustable, overrideStatus: .overrideCandidate, l10n: ja
        ).contains("上書き候補"))
      XCTAssertTrue(
        HarnessCatalogPresentation.listMeta(
          source: .repository, badge: trustable, overrideStatus: .overrideCandidate, l10n: en
        ).contains("Override candidate"))
    }
    for nonTrustable: HarnessCatalogEntryBadge in [.invalid, .unreadable, .dbUnavailable] {
      XCTAssertFalse(
        HarnessCatalogPresentation.listMeta(
          source: .repository, badge: nonTrustable, overrideStatus: .overrideCandidate, l10n: ja
        ).contains("上書き候補"), "\(nonTrustable) には上書き候補を出さない")
      XCTAssertFalse(
        HarnessCatalogPresentation.listMeta(
          source: .repository, badge: nonTrustable, overrideStatus: .overrideCandidate, l10n: en
        ).contains("Override candidate"))
    }

    // 実読込で同名ユーザー層がある不正・読込不能・DB 不可リポジトリ定義からも一覧行へ出ないことを確認。
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let repoDir = try makeDir("meta-override-repo", git: true)
    let userRoot = try makeDir("meta-override-user", git: false)
    let target = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: repoDir.path))
    try writeSkill(at: userRoot.appendingPathComponent("skills/dup-bad"), name: "dup-bad")
    try FileManager.default.createDirectory(
      at: repoDir.appendingPathComponent(".orbe/skills/dup-bad", isDirectory: true),
      withIntermediateDirectories: true)
    try writeSkill(at: userRoot.appendingPathComponent("skills/dup-ok"), name: "dup-ok")
    try writeSkill(at: repoDir.appendingPathComponent(".orbe/skills/dup-ok"), name: "dup-ok")

    let full = HarnessCatalogLoader.load(
      userRoot: userRoot, repositoryTarget: target, workspaceId: nil, config: store.snapshot()
    ).full
    let badRepo = try XCTUnwrap(
      full.skills.first {
        $0.identity == HarnessSkillIdentity(name: "dup-bad", source: .repository)
      }
    )
    let okRepo = try XCTUnwrap(
      full.skills.first { $0.identity == HarnessSkillIdentity(name: "dup-ok", source: .repository) }
    )
    XCTAssertEqual(badRepo.overrideStatus, .overrideCandidate, "前提: Resolver 側は .overrideCandidate")
    let badBadge = HarnessCatalogEntryBadge.classify(skill: badRepo, isConfigAvailable: true)
    let okBadge = HarnessCatalogEntryBadge.classify(skill: okRepo, isConfigAvailable: true)
    XCTAssertFalse(
      HarnessCatalogPresentation.listMeta(
        source: .repository, badge: badBadge, overrideStatus: badRepo.overrideStatus, l10n: ja
      ).contains("上書き候補"))
    XCTAssertTrue(
      HarnessCatalogPresentation.listMeta(
        source: .repository, badge: okBadge, overrideStatus: okRepo.overrideStatus, l10n: ja
      ).contains("上書き候補"))
  }

  /// 初回走査の着地前は DB 利用不可でも root 補足は `nil` を保ち、
  /// 走査着地後に設定 DB が利用不可へ落ちた場合は root 補足が「DB 利用不可」へ切り替わることを検証する。
  func testRootCatalogBadgesReflectLiveConfigDbUnavailabilityAfterScanCompletes() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let repoDir = try makeDir("live-db-unavail-repo", git: true)
    let userRoot = try makeDir("live-db-unavail-user", git: false)
    let ctx = makeContext(
      store: store, dir: repoDir, userRoot: userRoot,
      loadCatalogSummaryAsync: { _ in
        HarnessCatalogSummary(
          isConfigAvailable: true, untrustedSkillCount: 1, untrustedRoleCount: 2)
      })
    let palette = makePalette(context: ctx)
    let skillIdx = try XCTUnwrap(palette.rootRowIndex(for: .subpalette(.harnessSkills)))
    let roleIdx = try XCTUnwrap(palette.rootRowIndex(for: .subpalette(.harnessRoles)))
    XCTAssertNil(palette.render.rows[skillIdx].detail, "初回走査前は nil 契約を維持")
    XCTAssertNil(palette.render.rows[roleIdx].detail, "初回走査前は nil 契約を維持")

    palette.startHarnessCatalogScan()
    pumpMain(
      until: { palette.harnessSession?.catalogSummary.summary != nil },
      "初回走査が完了")

    XCTAssertEqual(palette.render.rows[skillIdx].detail, "未信頼 1")
    XCTAssertEqual(palette.render.rows[roleIdx].detail, "未信頼 2")

    // 初回走査後に設定 DB が利用不可へ落ちたら、root の再構築時に即座に「DB 利用不可」へ切り替わる。
    store.close()
    palette.refreshRootHarnessBadges()
    XCTAssertEqual(palette.render.rows[skillIdx].detail, "DB 利用不可")
    XCTAssertEqual(palette.render.rows[roleIdx].detail, "DB 利用不可")
  }
}
