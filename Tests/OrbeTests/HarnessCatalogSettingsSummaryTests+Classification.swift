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

    // 初回走査着地前は DB がすでに利用不可でも root 補足は nil のまま保つ（summary == nil 優先）。
    let closedStore = HarnessConfigStore.open()
    closedStore.close()
    XCTAssertFalse(closedStore.isAvailable)
    let closedPalette = makePalette(
      context: makeContext(store: closedStore, dir: repoDir, userRoot: userRoot))
    XCTAssertNil(closedPalette.render.rows[skillIdx].detail, "未走査時は DB 利用不可でも nil を維持")
    XCTAssertNil(closedPalette.render.rows[roleIdx].detail, "未走査時は DB 利用不可でも nil を維持")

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

  /// `HarnessRolesSubpaletteController` の入場・信頼操作で `HarnessCatalogSummarySession` が同期され、
  /// 先行非同期走査の古い結果が破棄されて root の「役割」行補足が巻き戻らないこと、
  /// および走査着地前に DB が利用不可へ落ちた場合も「DB 利用不可」が反映されることを検証する。
  func testRoleSubpaletteSummarySyncDiscardsStaleScanAndReflectsLiveDbUnavailability() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let repoDir = try makeDir("summary-roles-gen", git: true)
    let userRoot = try makeDir("summary-roles-gen-user", git: false)
    try writeRole(at: repoDir.appendingPathComponent(".orbe/roles/reviewer.md"))

    let staleGate = SummaryScanGate()
    let ctx1 = makeContext(
      store: store, dir: repoDir, userRoot: userRoot,
      loadCatalogSummaryAsync: { _ in
        await staleGate.scan(
          fallback: HarnessCatalogSummary(isConfigAvailable: true, untrustedRoleCount: 9))
      })
    let p1 = makePalette(context: ctx1)
    p1.startHarnessCatalogScan()
    pumpMain(until: { staleGate.pendingCount == 1 }, "先行走査が待機中")

    p1.openSubpalette(.harnessRoles)
    let roleCtrl = try XCTUnwrap(p1.activeSubpalette as? HarnessRolesSubpaletteController)
    let reviewerIdx = try XCTUnwrap(
      roleCtrl.catalogRows.firstIndex(
        of: .role(HarnessRoleIdentity(name: "reviewer", source: .repository))))
    p1.render.selected = reviewerIdx
    p1.render.onActivate()  // 詳細へ
    p1.render.onActivate()  // 信頼付与 → untrustedRoleCount == 0
    p1.render.onLeft()  // 一覧へ
    p1.render.onLeft()  // root へ

    pumpMain(
      until: { staleGate.cancelledCount == 1 && staleGate.completedCount == 1 },
      "役割サブパレット入場で先行タスクがキャンセル・終了される")
    nextTurn()
    let roleRootIdx = try XCTUnwrap(p1.rootRowIndex(for: .subpalette(.harnessRoles)))
    XCTAssertEqual(p1.harnessSession?.catalogSummary.summary?.untrustedRoleCount, 0)
    XCTAssertNil(
      p1.render.rows[roleRootIdx].detail, "信頼済みの最新結果（0 件）が古い先行走査で巻き戻らない")

    // 走査開始後〜着地前に設定 DB が利用不可へ落ちても、着地後に root 補足は「DB 利用不可」へ切り替わる。
    let midSummary = HarnessCatalogSummary(
      isConfigAvailable: true, untrustedSkillCount: 1, untrustedRoleCount: 3)
    let midGate = SummaryScanGate()
    let ctx2 = makeContext(
      store: store, dir: repoDir, userRoot: userRoot,
      loadCatalogSummaryAsync: { _ in
        await midGate.scan(fallback: midSummary)
      })
    let p2 = makePalette(context: ctx2)
    p2.startHarnessCatalogScan()
    pumpMain(until: { midGate.pendingCount == 1 })
    store.close()
    midGate.resolveAll(with: midSummary)
    pumpMain(until: { p2.harnessSession?.catalogSummary.summary != nil })
    let skillIdx2 = try XCTUnwrap(p2.rootRowIndex(for: .subpalette(.harnessSkills)))
    let roleIdx2 = try XCTUnwrap(p2.rootRowIndex(for: .subpalette(.harnessRoles)))
    XCTAssertEqual(p2.render.rows[skillIdx2].detail, "DB 利用不可")
    XCTAssertEqual(p2.render.rows[roleIdx2].detail, "DB 利用不可")
  }
}
