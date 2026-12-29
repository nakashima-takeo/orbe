import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class HarnessSharedRulesSettingsTests: OrbeTestCase {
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

  func makeContext(
    store: HarnessConfigStore,
    dir: URL?,
    workspaceName: String = "main"
  ) -> HarnessSettingsContext {
    let target = dir.flatMap { HarnessRepositoryTarget.resolve(path: $0.path) }
    return HarnessSettingsContext(
      configStore: store,
      workspaceId: UUID(),
      workspaceName: workspaceName,
      repositoryTarget: target,
      userRoot: TestScratch.caseDir,
      scheduleDebounce: { _, _ in {} },
      copyToClipboard: { _ in }
    )
  }

  func openSharedRules(
    context: HarnessSettingsContext
  ) throws -> (SettingsPaletteModel, HarnessSharedRulesSubpaletteController) {
    let palette = SettingsPaletteModel(
      values: ScopedSettingsValues(scope: .global, global: SettingsLayer()),
      fontNames: ["Menlo"],
      agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: .ja),
      harnessContext: context
    )
    palette.openSubpalette(.harnessSharedRules)
    let ctrl = try XCTUnwrap(palette.activeSubpalette as? HarnessSharedRulesSubpaletteController)
    return (palette, ctrl)
  }

  func rowIndex(
    of kind: HarnessSharedRuleRows.RowKind,
    in ctrl: HarnessSharedRulesSubpaletteController,
    file: StaticString = #filePath,
    line: UInt = #line
  ) throws -> Int {
    try XCTUnwrap(
      ctrl.overviewRows.firstIndex(of: kind), "行 \(kind) が見つからない", file: file, line: line)
  }

  func testTwoTabPolicyToggleRepositoryOverrideResetAndUnresolvedTarget() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let repoDir = try makeDir("shared-git", git: true)
    let ctx = makeContext(store: store, dir: repoDir)
    let repoScope = try XCTUnwrap(ctx.repositoryTarget?.scope)
    let (palette, ctrl) = try openSharedRules(context: ctx)

    XCTAssertEqual(palette.render.segments.map(\.label), ["グローバル既定", "このリポジトリ"])
    XCTAssertEqual(palette.render.segments[0].indicator, .none)

    let claudeRow = try rowIndex(of: .cliPolicy(file: .claudeMd, agent: .claude), in: ctrl)
    palette.render.selected = claudeRow
    XCTAssertTrue(palette.render.onRight())
    XCTAssertEqual(
      store.sharedInstructionPolicy(file: .claudeMd, agent: .claude, scope: .global), .orbeAppend)
    XCTAssertEqual(palette.render.segments[0].indicator, .saved)
    XCTAssertEqual(palette.render.selected, claudeRow, "トグル後も選択位置を維持")

    XCTAssertTrue(palette.render.onTab())
    XCTAssertEqual(ctrl.scopeTab, .repository)
    let repoClaudeRow = try rowIndex(of: .cliPolicy(file: .claudeMd, agent: .claude), in: ctrl)
    XCTAssertTrue(palette.render.rows[repoClaudeRow].inherited, "未上書きは継承表示")

    palette.render.selected = repoClaudeRow
    palette.render.onActivate()
    XCTAssertEqual(
      store.sharedInstructionPolicy(
        file: .claudeMd, agent: .claude, scope: .repository(repoScope)),
      .cliNative)
    XCTAssertFalse(palette.render.rows[repoClaudeRow].inherited)
    XCTAssertEqual(palette.render.segments[1].indicator, .saved)

    palette.render.onTapSegment(0)
    XCTAssertNotNil(palette.render.rows[claudeRow].detail, "グローバルタブにリポジトリ上書き注記を表示")

    palette.render.onTapSegment(1)
    palette.render.selected = repoClaudeRow
    palette.render.onDelete()
    XCTAssertNil(
      store.sharedInstructionPolicy(
        file: .claudeMd, agent: .claude, scope: .repository(repoScope)))
    XCTAssertTrue(palette.render.rows[repoClaudeRow].inherited)
    XCTAssertEqual(palette.render.segments[1].indicator, .none)

    let plainDir = try makeDir("shared-folder", git: false)
    let (plainPalette, plainCtrl) = try openSharedRules(
      context: makeContext(store: store, dir: plainDir))
    XCTAssertEqual(plainPalette.render.segments[1].label, "このフォルダ")
    plainPalette.render.onTapSegment(1)
    let plainAgentsRow = try rowIndex(of: .cliPolicy(file: .agentsMd, agent: .codex), in: plainCtrl)
    XCTAssertTrue(plainPalette.render.rows[plainAgentsRow].enabled)

    let (unresolvedPalette, unresolvedCtrl) = try openSharedRules(
      context: makeContext(store: store, dir: nil))
    unresolvedPalette.render.onTapSegment(1)
    XCTAssertEqual(unresolvedCtrl.overviewRows.first, .repositoryUnresolved)
    XCTAssertTrue(unresolvedPalette.render.rows[0].failure)
    let disabledRow = try rowIndex(
      of: .cliPolicy(file: .claudeMd, agent: .claude), in: unresolvedCtrl)
    XCTAssertFalse(unresolvedPalette.render.rows[disabledRow].enabled)
  }

  func testDetailViewTrustsPreviewedDigestProtectsAgainstTOCTOUAndSeparatesEnterFromDelete() throws
  {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let repoDir = try makeDir("shared-detail", git: true)
    let claudeFile = repoDir.appendingPathComponent("CLAUDE.md")
    try Data("初期ルール本文\n".utf8).write(to: claudeFile)

    let ctx = makeContext(store: store, dir: repoDir)
    let repoScope = try XCTUnwrap(ctx.repositoryTarget?.scope)
    try store.setSharedInstructionPolicy(
      .orbeAppend, file: .claudeMd, agent: .claude, scope: .global)
    let (palette, ctrl) = try openSharedRules(context: ctx)

    let statusRow = try rowIndex(of: .fileStatus(.claudeMd), in: ctrl)
    XCTAssertTrue(palette.render.rows[statusRow].enabled)
    let previewedDigest = try XCTUnwrap(ctrl.snapshot.entries.first?.digestSHA256)
    XCTAssertEqual(previewedDigest.count, 64)

    palette.render.selected = statusRow
    palette.render.onActivate()
    XCTAssertEqual(ctrl.page, .fileDetail(.claudeMd))
    XCTAssertTrue(palette.render.customBodyFocusesCard, "詳細確認面はカード器へフォーカスを立てる")

    try Data("改ざん後のルール本文\n".utf8).write(to: claudeFile)
    palette.render.onActivate()
    XCTAssertEqual(
      store.trustedSharedInstructionDigest(scope: repoScope, file: .claudeMd),
      previewedDigest, "改ざん後の未確認本文ではなくプレビュー時点の固定ダイジェストを記録")
    guard
      case .loaded(_, let newDigest, .untrusted, .digestChanged) =
        ctrl.snapshot.entries.first?.status
    else {
      return XCTFail("改ざんにより .digestChanged の未信頼へ復帰するはず")
    }
    XCTAssertNotEqual(newDigest, previewedDigest)

    palette.render.onActivate()
    XCTAssertEqual(
      store.trustedSharedInstructionDigest(scope: repoScope, file: .claudeMd), newDigest)
    guard case .loaded(_, _, .trusted, nil) = ctrl.snapshot.entries.first?.status else {
      return XCTFail("最新ダイジェストで信頼済みになるはず")
    }

    palette.render.onActivate()
    XCTAssertEqual(
      store.trustedSharedInstructionDigest(scope: repoScope, file: .claudeMd), newDigest,
      "信頼済み時の Enter は no-op")

    palette.render.onDelete()
    XCTAssertNil(
      store.trustedSharedInstructionDigest(scope: repoScope, file: .claudeMd),
      "⌫ で信頼を取り消す")

    palette.render.onEscape()
    XCTAssertEqual(ctrl.page, .overview)
    XCTAssertNotNil(palette.activeSubpalette, "詳細面の Esc で root まで戻らない")
    XCTAssertEqual(palette.render.selected, statusRow, "潜ったファイルの状態行へ選択復元")
  }

  func testInvalidAbsentAndCliNativeRowsAllowRevocationOnlyWhenTrustExists() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let repoDir = try makeDir("shared-invalid", git: true)
    let outside = TestScratch.caseDir.appendingPathComponent("outside-\(UUID().uuidString).md")
    try Data("outside-secret".utf8).write(to: outside)
    try FileManager.default.createSymbolicLink(
      atPath: repoDir.appendingPathComponent("CLAUDE.md").path, withDestinationPath: outside.path)

    let ctx = makeContext(store: store, dir: repoDir)
    let repoScope = try XCTUnwrap(ctx.repositoryTarget?.scope)
    try store.setSharedInstructionPolicy(
      .orbeAppend, file: .claudeMd, agent: .claude, scope: .global)

    let (palette, ctrl) = try openSharedRules(context: ctx)
    let claudeStatusIdx = try rowIndex(of: .fileStatus(.claudeMd), in: ctrl)
    let agentsStatusIdx = try rowIndex(of: .fileStatus(.agentsMd), in: ctrl)
    XCTAssertFalse(palette.render.rows[claudeStatusIdx].enabled, "信頼なし異常行は選択不可")
    XCTAssertTrue(palette.render.rows[claudeStatusIdx].failure)
    XCTAssertEqual(ctrl.snapshot.entries.first { $0.file == .agentsMd }?.status, .skippedCliNative)
    XCTAssertFalse(palette.render.rows[agentsStatusIdx].enabled, "信頼なし cli-native 行は選択不可")

    let oldDigest = String(repeating: "a", count: 64)
    try store.setSharedInstructionTrust(
      scope: repoScope, file: .claudeMd, digestSHA256: oldDigest)
    try store.setSharedInstructionTrust(
      scope: repoScope, file: .agentsMd, digestSHA256: oldDigest)

    let (withTrustPalette, withTrustCtrl) = try openSharedRules(context: ctx)
    let invalidWithTrustIdx = try rowIndex(of: .fileStatus(.claudeMd), in: withTrustCtrl)
    let skippedWithTrustIdx = try rowIndex(of: .fileStatus(.agentsMd), in: withTrustCtrl)
    XCTAssertTrue(withTrustPalette.render.rows[invalidWithTrustIdx].enabled, "信頼記録あり異常行は取消可")
    XCTAssertTrue(
      withTrustPalette.render.rows[skippedWithTrustIdx].enabled, "信頼記録あり cli-native 行は取消可")

    withTrustPalette.render.selected = invalidWithTrustIdx
    withTrustPalette.render.onActivate()
    XCTAssertEqual(withTrustCtrl.page, .fileDetail(.claudeMd))
    withTrustPalette.render.onDelete()
    XCTAssertNil(
      store.trustedSharedInstructionDigest(scope: repoScope, file: .claudeMd))
    withTrustPalette.render.onLeft()
    XCTAssertEqual(withTrustCtrl.page, .overview)
    XCTAssertFalse(
      withTrustPalette.render.rows[invalidWithTrustIdx].enabled, "取消後は選択不可の失敗行へ戻る")

    try store.setSharedInstructionPolicy(
      .orbeAppend, file: .agentsMd, agent: .claude, scope: .global)
    let (absentTrustPalette, absentTrustCtrl) = try openSharedRules(context: ctx)
    XCTAssertEqual(
      absentTrustCtrl.snapshot.entries.first { $0.file == .agentsMd }?.status, .absent,
      "前提: orbe-append 設定下で実ファイル不在のため .absent になる")
    let absentIdx = try rowIndex(of: .fileStatus(.agentsMd), in: absentTrustCtrl)
    XCTAssertTrue(absentTrustPalette.render.rows[absentIdx].enabled, "信頼記録あり .absent 行は詳細面から取消可")

    absentTrustPalette.render.selected = absentIdx
    absentTrustPalette.render.onActivate()
    XCTAssertEqual(absentTrustCtrl.page, .fileDetail(.agentsMd))
    absentTrustPalette.render.onDelete()
    XCTAssertNil(
      store.trustedSharedInstructionDigest(scope: repoScope, file: .agentsMd))
    absentTrustPalette.render.onLeft()
    XCTAssertEqual(absentTrustCtrl.page, .overview)
    XCTAssertFalse(
      absentTrustPalette.render.rows[absentIdx].enabled, "信頼記録なしの .absent 行は選択不可へ戻る")
  }

  func testDbUnavailableAndWriteFailuresSurfaceErrorsCleanly() throws {
    let repoDir = try makeDir("shared-err", git: true)
    try Data("rule".utf8).write(to: repoDir.appendingPathComponent("CLAUDE.md"))

    let refused = HarnessConfigStore(opening: .refused("locked"))
    let (refusedPalette, refusedCtrl) = try openSharedRules(
      context: makeContext(store: refused, dir: repoDir))
    XCTAssertTrue(refusedPalette.render.rows[0].failure)
    let claudeRow = try rowIndex(
      of: .cliPolicy(file: .claudeMd, agent: .claude), in: refusedCtrl)
    XCTAssertFalse(refusedPalette.render.rows[claudeRow].enabled)

    let folder = TestScratch.caseDir.appendingPathComponent("shared-trig/config", isDirectory: true)
    let seed = HarnessConfigStore.open(folder: folder)
    seed.close()
    let raw = try SQLiteDatabase(url: folder.appendingPathComponent("db.sqlite"))
    let loaded = try HarnessConfigDatabase.verifyAndLoadInitial(raw)
    let store = HarnessConfigStore(
      opening: .opened(.init(database: HarnessConfigDatabase(raw), initialState: loaded)))
    defer { store.close() }

    try raw.exec(
      """
      CREATE TRIGGER block_policy BEFORE INSERT ON global_shared_instruction_policies
      BEGIN SELECT RAISE(ABORT, 'policy-blocked'); END;
      CREATE TRIGGER block_trust_insert BEFORE INSERT ON shared_instruction_trust
      BEGIN SELECT RAISE(ABORT, 'trust-blocked'); END;
      """)

    let (palette, ctrl) = try openSharedRules(context: makeContext(store: store, dir: repoDir))
    let policyIdx = try rowIndex(of: .cliPolicy(file: .claudeMd, agent: .claude), in: ctrl)
    palette.render.selected = policyIdx
    palette.render.onActivate()
    XCTAssertNotNil(ctrl.overviewError, "方針保存失敗で overviewError を表示")
    XCTAssertTrue(palette.render.rows[0].failure)

    try raw.exec("DROP TRIGGER block_policy;")
    let refreshedPolicyIdx = try rowIndex(
      of: .cliPolicy(file: .claudeMd, agent: .claude), in: ctrl)
    palette.render.selected = refreshedPolicyIdx
    palette.render.onActivate()
    XCTAssertNil(ctrl.overviewError, "成功した次操作で overviewError がクリアされる")

    let statusIdx = try rowIndex(of: .fileStatus(.claudeMd), in: ctrl)
    palette.render.selected = statusIdx
    palette.render.onActivate()
    palette.render.onActivate()
    XCTAssertNotNil(ctrl.detailError, "信頼保存失敗で detailError を表示")
    palette.render.onLeft()
    XCTAssertNil(ctrl.detailError, "一覧へ戻ると detailError がクリアされる")
  }

  func testRuntimeDbCorruptionUpdatesSnapshotAvailabilityOnOverview() throws {
    let fx = try openCorruptibleStore(subdir: "shared-corrupt")
    defer { fx.store.close() }

    let repoDir = try makeDir("shared-corrupt-repo", git: true)
    let (palette, ctrl) = try openSharedRules(context: makeContext(store: fx.store, dir: repoDir))

    try corruptDatabase(at: fx.dbFile, raw: fx.raw)

    let policyIdx = try rowIndex(of: .cliPolicy(file: .claudeMd, agent: .claude), in: ctrl)
    palette.render.selected = policyIdx
    palette.render.onActivate()
    XCTAssertFalse(fx.store.isAvailable, "前提: 破損で DB が利用不可になった")

    XCTAssertFalse(ctrl.snapshot.isConfigAvailable, "DB 破損後は snapshot も利用不可へ同期される")
    XCTAssertFalse(ctrl.configSnapshot.isAvailable, "configSnapshot も同時に利用不可へ同期される")
    let updatedPolicyIdx = try rowIndex(
      of: .cliPolicy(file: .claudeMd, agent: .claude), in: ctrl)
    XCTAssertFalse(palette.render.rows[updatedPolicyIdx].enabled, "DB 破損後は全 CLI 行が無効化される")
  }
}
