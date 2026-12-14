import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 設定パレット「スキル」サブパレット（一覧 → 詳細の 2 段ドリル）の信頼付与（TOCTOU 保護）・
/// 信頼取消・不在信頼記録取消・入力欄挿入ガード・未信頼表示安全化・DB 利用不可時 fail-closed を守る。
///
/// 壊れると何が起きるか: プレビュー後に改ざんされたスキルを誤信頼する、信頼済み状態での `Enter` 連打で
/// 誤取消する、被上書きユーザー層や未信頼スキルをコンポーザへ誤挿入する、または `description` 内の
/// 不可視文字を見落として偽装表示される。
@MainActor
final class HarnessSkillsSettingsTests: OrbeTestCase {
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

  func writeSkill(
    at dir: URL, name: String, desc: String = "説明", body: String = "本文"
  ) throws {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try Data("---\nname: \(name)\ndescription: \(desc)\n---\n\(body)\n".utf8)
      .write(to: dir.appendingPathComponent("SKILL.md"))
  }

  func makeContext(
    store: HarnessConfigStore,
    dir: URL?,
    userRoot: URL? = nil,
    canInsert: @escaping () -> Bool = { false },
    insert: @escaping (String) -> Bool = { _ in false }
  ) -> HarnessSettingsContext {
    let target = dir.flatMap { HarnessRepositoryTarget.resolve(path: $0.path) }
    let resolvedUserRoot =
      userRoot
      ?? TestScratch.caseDir.appendingPathComponent(
        "skill-user-\(UUID().uuidString)", isDirectory: true)
    return HarnessSettingsContext(
      configStore: store,
      workspaceId: UUID(),
      workspaceName: "main-ws",
      workspaceRootPath: dir?.path ?? "/nonexistent/orbe-missing",
      tabCwd: dir?.path,
      repositoryTarget: target,
      effectiveHarnessDefaultAgent: .claude,
      userRoot: resolvedUserRoot,
      scheduleDebounce: { _, _ in {} },
      copyToClipboard: { _ in },
      canInsertIntoComposer: canInsert,
      insertIntoComposer: insert)
  }

  func openSkills(
    context: HarnessSettingsContext
  ) throws -> (SettingsPaletteModel, HarnessSkillsSubpaletteController) {
    let palette = SettingsPaletteModel(
      values: ScopedSettingsValues(scope: .global, global: SettingsLayer()),
      fontNames: ["Menlo"],
      agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: .ja),
      harnessContext: context)
    palette.openSubpalette(.harnessSkills)
    let ctrl = try XCTUnwrap(palette.activeSubpalette as? HarnessSkillsSubpaletteController)
    return (palette, ctrl)
  }

  func rowIndex(
    of kind: HarnessSkillRows.RowKind,
    in ctrl: HarnessSkillsSubpaletteController,
    file: StaticString = #filePath,
    line: UInt = #line
  ) throws -> Int {
    try XCTUnwrap(
      ctrl.listRows.firstIndex(of: kind), "行 \(kind) が見つからない", file: file, line: line)
  }

  /// プレビュー時点の固定 SHA-256 での信頼記録（TOCTOU 保護）、`Enter` と `⌫` の責務分離、
  /// 同名ユーザー層の上書き減光、不在信頼記録の取消後一覧復帰と選択復元を検証する。
  func testSkillDrillTrustPreventsTOCTOUSeparatesEnterFromDeleteAndRevokesAbsent() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let repoDir = try makeDir("skill-drill", git: true)
    let userRoot = try makeDir("skill-drill-user", git: false)
    let repoSkillDir = repoDir.appendingPathComponent(".orbe/skills/deploy", isDirectory: true)
    try writeSkill(at: userRoot.appendingPathComponent("skills/deploy"), name: "deploy")
    try writeSkill(at: userRoot.appendingPathComponent("skills/legacy"), name: "legacy")
    try writeSkill(at: repoSkillDir, name: "deploy", body: "初期手順")

    let ctx = makeContext(store: store, dir: repoDir, userRoot: userRoot)
    let scope = try XCTUnwrap(ctx.repositoryTarget?.scope)
    try store.setTrust(
      scope: scope, kind: .skill, name: "legacy", digestSHA256: String(repeating: "a", count: 64))

    let (palette, ctrl) = try openSkills(context: ctx)
    let deployRepo = HarnessSkillIdentity(name: "deploy", source: .repository)
    let deployUser = HarnessSkillIdentity(name: "deploy", source: .user)
    let repoIdx = try rowIndex(of: .skill(deployRepo), in: ctrl)
    let previewedDigest = try XCTUnwrap(
      ctrl.catalog.full.skills.first { $0.identity == deployRepo }?.digestSHA256)
    XCTAssertEqual(previewedDigest.count, 64)

    // 詳細表示中にディスクを改ざんしても、Enter はプレビュー時点の固定ダイジェストを記録する。
    palette.render.selected = repoIdx
    palette.render.onActivate()
    XCTAssertEqual(ctrl.page, .detail(deployRepo))
    XCTAssertTrue(palette.render.customBodyFocusesCard)
    try writeSkill(at: repoSkillDir, name: "deploy", body: "改ざん後の手順")
    palette.render.onActivate()

    XCTAssertEqual(
      store.trustedDigest(scope: scope, kind: .skill, name: "deploy"), previewedDigest,
      "改ざん後ではなくプレビュー時点の固定ダイジェストを記録する")
    let changedEntry = try XCTUnwrap(ctrl.catalog.full.skills.first { $0.identity == deployRepo })
    XCTAssertEqual(changedEntry.untrustedReason, .digestChanged)
    let updatedDigest = try XCTUnwrap(changedEntry.digestSHA256)
    XCTAssertNotEqual(updatedDigest, previewedDigest)

    // 最新内容で再 Enter → 信頼済み・有効になり、同名ユーザー層が被上書き減光になる。
    palette.render.onActivate()
    XCTAssertEqual(store.trustedDigest(scope: scope, kind: .skill, name: "deploy"), updatedDigest)
    palette.render.onActivate()
    XCTAssertEqual(
      store.trustedDigest(scope: scope, kind: .skill, name: "deploy"), updatedDigest,
      "挿入不可環境では信頼済み時の Enter で誤取消しない")

    palette.render.onEscape()
    XCTAssertEqual(ctrl.page, .list)
    XCTAssertEqual(palette.render.selected, try rowIndex(of: .skill(deployRepo), in: ctrl))
    let userIdx = try rowIndex(of: .skill(deployUser), in: ctrl)
    XCTAssertTrue(palette.render.rows[userIdx].dimmed, "上書きされたユーザー層は減光表示")

    // ⌫ は取消専用、不在信頼記録（同名ユーザー層あり）は ⌫ で取消後に一覧へ自動復帰する。
    palette.render.selected = try rowIndex(of: .skill(deployRepo), in: ctrl)
    XCTAssertTrue(palette.render.onRight())
    palette.render.onDelete()
    XCTAssertNil(store.trustedDigest(scope: scope, kind: .skill, name: "deploy"))
    palette.render.onLeft()

    let absentIdx = try rowIndex(of: .absentTrust("legacy"), in: ctrl)
    palette.render.selected = absentIdx
    palette.render.onActivate()
    XCTAssertEqual(ctrl.page, .absentTrust("legacy"))
    palette.render.onActivate()
    XCTAssertNotNil(
      store.trustedDigest(scope: scope, kind: .skill, name: "legacy"), "不在信頼で Enter 無効")
    palette.render.onDelete()
    XCTAssertNil(store.trustedDigest(scope: scope, kind: .skill, name: "legacy"))
    XCTAssertEqual(ctrl.page, .list, "不在信頼の取消成功で一覧へ自動復帰する")
  }

  /// スキル詳細の「入力欄へ挿入」が有効かつ `canInsertIntoComposer() == true` 時のみ `/<name> ` を
  /// 前置挿入してパレットを閉じ、未信頼・不正・被上書きユーザー層・挿入失敗では閉鎖しないことを検証する。
  func testSkillInsertGuardsActiveEffectiveStateAndDismissesOnSuccess() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let repoDir = try makeDir("skill-insert", git: true)
    let userRoot = try makeDir("skill-insert-user", git: false)
    try writeSkill(at: userRoot.appendingPathComponent("skills/deploy"), name: "deploy")
    try writeSkill(at: repoDir.appendingPathComponent(".orbe/skills/deploy"), name: "deploy")
    let brokenDir = repoDir.appendingPathComponent(".orbe/skills/broken", isDirectory: true)
    try FileManager.default.createDirectory(at: brokenDir, withIntermediateDirectories: true)

    var composerReady = false
    var insertResult = true
    var inserted: [String] = []
    var dismissCount = 0
    let ctx = makeContext(
      store: store, dir: repoDir, userRoot: userRoot,
      canInsert: { composerReady },
      insert: { text in
        inserted.append(text)
        return insertResult
      })
    let (palette, ctrl) = try openSkills(context: ctx)
    palette.onDismiss = { dismissCount += 1 }
    let repoDeploy = HarnessSkillIdentity(name: "deploy", source: .repository)
    let userDeploy = HarnessSkillIdentity(name: "deploy", source: .user)
    let broken = HarnessSkillIdentity(name: "broken", source: .repository)

    // 1. 未信頼時は canInsertIntoComposer == true でも Enter は信頼専用（挿入・閉鎖しない）。
    composerReady = true
    palette.render.selected = try rowIndex(of: .skill(repoDeploy), in: ctrl)
    palette.render.onActivate()
    palette.render.onActivate()
    XCTAssertTrue(inserted.isEmpty, "未信頼時の Enter は信頼専用で挿入しない")
    XCTAssertEqual(dismissCount, 0)

    // 2. 信頼済み有効でも canInsertIntoComposer == false なら挿入・閉鎖しない。
    composerReady = false
    palette.render.onActivate()
    XCTAssertTrue(inserted.isEmpty)
    XCTAssertEqual(dismissCount, 0)

    // 3. 挿入失敗（false）時はパレットを閉じない。
    composerReady = true
    insertResult = false
    palette.render.onActivate()
    XCTAssertEqual(inserted, ["/deploy "])
    XCTAssertEqual(dismissCount, 0, "挿入失敗時はパレットを閉じない")

    // 4. 挿入成功（true）時は `/deploy ` を挿入してパレットを閉じる。
    insertResult = true
    palette.render.onActivate()
    XCTAssertEqual(inserted, ["/deploy ", "/deploy "])
    XCTAssertEqual(dismissCount, 1, "挿入成功でパレットを閉じる")

    // 5. 上書きされ非実効のユーザー層スキルと不正スキルでは挿入も閉鎖も起きない。
    palette.render.onLeft()
    for targetId in [userDeploy, broken] {
      palette.render.selected = try rowIndex(of: .skill(targetId), in: ctrl)
      palette.render.onActivate()
      palette.render.onActivate()
      palette.render.onLeft()
    }
    XCTAssertEqual(inserted.count, 2, "被上書きユーザー層・不正スキルは挿入されない")
    XCTAssertEqual(dismissCount, 1)
  }

  /// `HarnessSkillDetailModel` が `description`（1,024 スカラー上限）と `body` 双方の不可視文字を
  /// 検知・可視化し、DB 利用不可時はリポジトリ層のダイジェスト・信頼・取消・挿入を fail-closed 遮断する。
  func testSkillDetailModelSanitizesDescriptionAndBodyAndFailsClosedWhenDbUnavailable() {
    let digest = String(repeating: "c", count: 64)
    let hiddenDescEntry = HarnessSkillCatalogEntry(
      identity: HarnessSkillIdentity(name: "desc-hidden", source: .repository),
      directoryPath: "/tmp/desc-hidden", filePath: "/tmp/desc-hidden/SKILL.md",
      description: "安全\u{202E}偽装", body: "通常の本文", digestSHA256: digest,
      trustState: .untrusted, untrustedReason: .notRecorded, validity: .valid,
      diagnostics: [], isActive: false, canTrust: true, overrideStatus: .none)

    let openModel = HarnessSkillDetailModel(
      entry: hiddenDescEntry, trustedDigest: digest, isConfigAvailable: true,
      canInsertIntoComposer: true, errorMessage: nil)
    XCTAssertEqual(
      openModel.descriptionDisplay?.hasHiddenCharacters, true, "description のみの不可視文字も検知する")
    XCTAssertEqual(openModel.descriptionDisplay?.rawPreview.text, "安全\\u{202E}偽装")
    XCTAssertFalse(openModel.bodyPreview?.containsHiddenCharacters ?? true)
    XCTAssertEqual(openModel.entry.body, "通常の本文")

    let longDescEntry = HarnessSkillCatalogEntry(
      identity: HarnessSkillIdentity(name: "long-desc", source: .user),
      directoryPath: "/tmp/long-desc", filePath: "/tmp/long-desc/SKILL.md",
      description: String(repeating: "あ", count: 1_200), body: "body\u{E0041}", digestSHA256: nil,
      trustState: .trusted, untrustedReason: nil, validity: .valid,
      diagnostics: [], isActive: true, canTrust: false, overrideStatus: .none)
    let userModel = HarnessSkillDetailModel(
      entry: longDescEntry, trustedDigest: nil, isConfigAvailable: false,
      canInsertIntoComposer: true, errorMessage: nil)
    XCTAssertEqual(userModel.descriptionDisplay?.rawPreview.truncated, true)
    XCTAssertEqual(userModel.descriptionDisplay?.rawPreview.text.unicodeScalars.count, 1_024)
    XCTAssertEqual(
      userModel.bodyPreview?.containsHiddenCharacters, true, "body 側の不可視文字も検知する")
    XCTAssertFalse(userModel.isRepoBlockedByDb)
    XCTAssertTrue(userModel.canInsert, "ユーザー層スキルは DB 利用不可でも挿入可能")

    let activeRepo = HarnessSkillCatalogEntry(
      identity: HarnessSkillIdentity(name: "repo-active", source: .repository),
      directoryPath: "/tmp/repo-active", filePath: "/tmp/repo-active/SKILL.md",
      description: "desc", body: "body", digestSHA256: digest,
      trustState: .trusted, untrustedReason: nil, validity: .valid,
      diagnostics: [], isActive: true, canTrust: true, overrideStatus: .none)
    let blockedModel = HarnessSkillDetailModel(
      entry: activeRepo, trustedDigest: digest, isConfigAvailable: false,
      canInsertIntoComposer: true, errorMessage: nil)
    XCTAssertTrue(blockedModel.isRepoBlockedByDb)
    XCTAssertNil(blockedModel.loadedDigest)
    XCTAssertNil(blockedModel.trustedDigest)
    XCTAssertFalse(blockedModel.canTrust)
    XCTAssertFalse(blockedModel.canRevoke)
    XCTAssertFalse(blockedModel.canInsert)
  }
}
