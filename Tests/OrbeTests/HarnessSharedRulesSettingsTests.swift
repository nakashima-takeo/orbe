import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 設定パレット「チーム共有ルール」サブパレット（`HarnessSharedRulesSubpaletteController`）の
/// 2 タブ方針切替・リポジトリ上書き解除・2 段ドリル詳細確認・固定ダイジェスト信頼（TOCTOU 保護）・
/// 信頼取消・異常診断・DB 書込失敗エラーを守る。
///
/// 壊れると何が起きるか: `CLAUDE.md`/`AGENTS.md` の補完方針や上書き解除が保存されない、詳細画面で
/// プレビューした内容と異なる改ざん後ファイルを誤信頼する、信頼済み状態での `Enter` 連打で誤取消する、
/// または過去の信頼記録が残った symlink 脱出/不在ファイルの信頼を取り消せなくなる。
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
    workspaceName: String = "main",
    copyToClipboard: @escaping (String) -> Void = { _ in }
  ) -> HarnessSettingsContext {
    let target = dir.flatMap { HarnessRepositoryTarget.resolve(path: $0.path) }
    return HarnessSettingsContext(
      configStore: store,
      workspaceId: UUID(),
      workspaceName: workspaceName,
      workspaceRootPath: dir?.path ?? "/nonexistent/orbe-unresolved",
      tabCwd: dir?.path,
      repositoryTarget: target,
      effectiveHarnessDefaultAgent: .claude,
      userRoot: TestScratch.caseDir,
      scheduleDebounce: { _, _ in {} },
      copyToClipboard: copyToClipboard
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

  /// グローバル既定・このリポジトリ（非 git では「このフォルダ」）2 タブでの方針切替、
  /// リポジトリ上書きの継承表示と `⌫` 解除、対象未解決時の操作抑止を検証する。
  func testTwoTabPolicyToggleRepositoryOverrideResetAndUnresolvedTarget() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let repoDir = try makeDir("shared-git", git: true)
    let ctx = makeContext(store: store, dir: repoDir)
    let repoScope = try XCTUnwrap(ctx.repositoryTarget?.scope)
    let (palette, ctrl) = try openSharedRules(context: ctx)

    XCTAssertEqual(palette.render.segments.map(\.label), ["グローバル既定", "このリポジトリ"])
    XCTAssertEqual(palette.render.segments[0].indicator, .none)

    // グローバルタブで CLAUDE.md × claude を orbe-append へ反転（→ でも Enter と同じ反転）。
    let claudeRow = try rowIndex(of: .cliPolicy(file: .claudeMd, agent: .claude), in: ctrl)
    palette.render.selected = claudeRow
    XCTAssertTrue(palette.render.onRight())
    XCTAssertEqual(
      store.sharedInstructionPolicy(file: .claudeMd, agent: .claude, scope: .global), .orbeAppend)
    XCTAssertEqual(palette.render.segments[0].indicator, .saved)
    XCTAssertEqual(palette.render.selected, claudeRow, "トグル後も選択位置を維持")

    // リポジトリタブへ切り替え: 未上書きは継承表示、Enter で cli-native へ上書き、⌫ で継承復帰。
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

    // グローバルタブへ戻るとリポジトリ上書き注記が付く。
    palette.render.onTapSegment(0)
    XCTAssertNotNil(palette.render.rows[claudeRow].detail, "グローバルタブにリポジトリ上書き注記を表示")

    // リポジトリタブで ⌫ を押すと上書き解除され継承へ戻る。
    palette.render.onTapSegment(1)
    palette.render.selected = repoClaudeRow
    palette.render.onDelete()
    XCTAssertNil(
      store.sharedInstructionPolicy(
        file: .claudeMd, agent: .claude, scope: .repository(repoScope)))
    XCTAssertTrue(palette.render.rows[repoClaudeRow].inherited)
    XCTAssertEqual(palette.render.segments[1].indicator, .none)

    // 非 git フォルダは「このフォルダ」表記で同様に編集可能。
    let plainDir = try makeDir("shared-folder", git: false)
    let (plainPalette, plainCtrl) = try openSharedRules(
      context: makeContext(store: store, dir: plainDir))
    XCTAssertEqual(plainPalette.render.segments[1].label, "このフォルダ")
    plainPalette.render.onTapSegment(1)
    let plainAgentsRow = try rowIndex(of: .cliPolicy(file: .agentsMd, agent: .codex), in: plainCtrl)
    XCTAssertTrue(plainPalette.render.rows[plainAgentsRow].enabled)

    // 対象未解決時はリポジトリタブで先頭に失敗行を出し CLI 行を全て無効化する。
    let (unresolvedPalette, unresolvedCtrl) = try openSharedRules(
      context: makeContext(store: store, dir: nil))
    unresolvedPalette.render.onTapSegment(1)
    XCTAssertEqual(unresolvedCtrl.overviewRows.first, .repositoryUnresolved)
    XCTAssertTrue(unresolvedPalette.render.rows[0].failure)
    let disabledRow = try rowIndex(
      of: .cliPolicy(file: .claudeMd, agent: .claude), in: unresolvedCtrl)
    XCTAssertFalse(unresolvedPalette.render.rows[disabledRow].enabled)
  }

  /// 2 段ドリル詳細確認面の契約: プレビュー時点の固定 64 桁ダイジェストで信頼記録（TOCTOU 保護）、
  /// 信頼済み時の `Enter` 非取消、`⌫` 単独での信頼取消、`←`/`Esc` での一覧元ファイル行復帰を検証する。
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

    // 詳細確認面へ潜る。
    palette.render.selected = statusRow
    palette.render.onActivate()
    XCTAssertEqual(ctrl.page, .fileDetail(.claudeMd))
    XCTAssertTrue(palette.render.customBodyFocusesCard, "詳細確認面はカード器へフォーカスを立てる")

    // 詳細表示中にディスク上のファイルを改ざんしても、Enter はプレビュー時点の固定ダイジェストを信頼する。
    try Data("改ざん後のルール本文\n".utf8).write(to: claudeFile)
    palette.render.onActivate()
    XCTAssertEqual(
      store.trustedDigest(scope: repoScope, kind: .instructionFile, name: "CLAUDE.md"),
      previewedDigest, "改ざん後の未確認本文ではなくプレビュー時点の固定ダイジェストを記録")
    guard
      case .loaded(_, let newDigest, .untrusted, .digestChanged) =
        ctrl.snapshot.entries.first?.status
    else {
      return XCTFail("改ざんにより .digestChanged の未信頼へ復帰するはず")
    }
    XCTAssertNotEqual(newDigest, previewedDigest)

    // 改ざん後の最新内容を確認したうえで再度 Enter を押すと最新ダイジェストで信頼済みになる。
    palette.render.onActivate()
    XCTAssertEqual(
      store.trustedDigest(scope: repoScope, kind: .instructionFile, name: "CLAUDE.md"), newDigest)
    guard case .loaded(_, _, .trusted, nil) = ctrl.snapshot.entries.first?.status else {
      return XCTFail("最新ダイジェストで信頼済みになるはず")
    }

    // 信頼済み状態で Enter を再押下しても誤取消しない（対: ⌫ なら取り消される）。
    palette.render.onActivate()
    XCTAssertEqual(
      store.trustedDigest(scope: repoScope, kind: .instructionFile, name: "CLAUDE.md"), newDigest,
      "信頼済み時の Enter は no-op")

    palette.render.onDelete()
    XCTAssertNil(
      store.trustedDigest(scope: repoScope, kind: .instructionFile, name: "CLAUDE.md"),
      "⌫ で信頼を取り消す")

    // Esc は詳細面から一覧へ 1 段だけ戻り、元ファイルの状態行へ選択を復元する。
    palette.render.onEscape()
    XCTAssertEqual(ctrl.page, .overview)
    XCTAssertNotNil(palette.activeSubpalette, "詳細面の Esc で root まで戻らない")
    XCTAssertEqual(palette.render.selected, statusRow, "潜ったファイルの状態行へ選択復元")
  }

  /// symlink 脱出異常（`.invalid`）・不在（`.absent`）・`cli-native`（`.skippedCliNative`）の各状態で、
  /// 既存信頼記録が無いと詳細確認面へ潜れないが、既存信頼記録があれば潜って `⌫` で取消でき、
  /// 取消後は非活性へ戻ることを検証する。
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

    // 1. 信頼記録なしの .invalid（CLAUDE.md）と .skippedCliNative（AGENTS.md）は選択不可。
    let (palette, ctrl) = try openSharedRules(context: ctx)
    let claudeStatusIdx = try rowIndex(of: .fileStatus(.claudeMd), in: ctrl)
    let agentsStatusIdx = try rowIndex(of: .fileStatus(.agentsMd), in: ctrl)
    XCTAssertFalse(palette.render.rows[claudeStatusIdx].enabled, "信頼なし異常行は選択不可")
    XCTAssertTrue(palette.render.rows[claudeStatusIdx].failure)
    XCTAssertEqual(ctrl.snapshot.entries.first { $0.file == .agentsMd }?.status, .skippedCliNative)
    XCTAssertFalse(palette.render.rows[agentsStatusIdx].enabled, "信頼なし cli-native 行は選択不可")

    // 2. 過去の信頼記録があれば .invalid・.skippedCliNative とも活性になり、詳細面で ⌫ 取消後は非活性へ戻る。
    let oldDigest = String(repeating: "a", count: 64)
    try store.setTrust(
      scope: repoScope, kind: .instructionFile, name: "CLAUDE.md", digestSHA256: oldDigest)
    try store.setTrust(
      scope: repoScope, kind: .instructionFile, name: "AGENTS.md", digestSHA256: oldDigest)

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
      store.trustedDigest(scope: repoScope, kind: .instructionFile, name: "CLAUDE.md"))
    withTrustPalette.render.onLeft()
    XCTAssertEqual(withTrustCtrl.page, .overview)
    XCTAssertFalse(
      withTrustPalette.render.rows[invalidWithTrustIdx].enabled, "取消後は選択不可の失敗行へ戻る")

    // 3. AGENTS.md を .orbeAppend 設定下・実ファイル不在の .absent 状態にし、信頼あり時のみ詳細面から取消可を検証。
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
      store.trustedDigest(scope: repoScope, kind: .instructionFile, name: "AGENTS.md"))
    absentTrustPalette.render.onLeft()
    XCTAssertEqual(absentTrustCtrl.page, .overview)
    XCTAssertFalse(
      absentTrustPalette.render.rows[absentIdx].enabled, "信頼記録なしの .absent 行は選択不可へ戻る")
  }

  /// DB 利用不可（`.refused`）時の抑止と、書込失敗（SQLite トリガー）時の `overviewError` /
  /// `detailError` 表示および画面操作でのクリアを検証する。
  func testDbUnavailableAndWriteFailuresSurfaceErrorsCleanly() throws {
    let repoDir = try makeDir("shared-err", git: true)
    try Data("rule".utf8).write(to: repoDir.appendingPathComponent("CLAUDE.md"))

    // 1. DB 利用不可時は先頭失敗行＋全 CLI 行無効化。
    let refused = HarnessConfigStore(opening: .refused("locked"))
    let (refusedPalette, refusedCtrl) = try openSharedRules(
      context: makeContext(store: refused, dir: repoDir))
    XCTAssertTrue(refusedPalette.render.rows[0].failure)
    let claudeRow = try rowIndex(
      of: .cliPolicy(file: .claudeMd, agent: .claude), in: refusedCtrl)
    XCTAssertFalse(refusedPalette.render.rows[claudeRow].enabled)

    // 2. 書込失敗トリガーで overviewError / detailError を表示し、次操作でクリアする。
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
      CREATE TRIGGER block_trust_insert BEFORE INSERT ON repository_trust
      BEGIN SELECT RAISE(ABORT, 'trust-blocked'); END;
      """)

    let (palette, ctrl) = try openSharedRules(context: makeContext(store: store, dir: repoDir))
    let policyIdx = try rowIndex(of: .cliPolicy(file: .claudeMd, agent: .claude), in: ctrl)
    palette.render.selected = policyIdx
    palette.render.onActivate()
    XCTAssertNotNil(ctrl.overviewError, "方針保存失敗で overviewError を表示")
    XCTAssertTrue(palette.render.rows[0].failure)

    // ポリシー制限だけ外して有効化し、詳細面で信頼保存失敗（detailError）と戻りのクリアを検証。
    try raw.exec("DROP TRIGGER block_policy;")
    let refreshedPolicyIdx = try rowIndex(
      of: .cliPolicy(file: .claudeMd, agent: .claude), in: ctrl)
    palette.render.selected = refreshedPolicyIdx
    palette.render.onActivate()
    XCTAssertNil(ctrl.overviewError, "成功した次操作で overviewError がクリアされる")

    let statusIdx = try rowIndex(of: .fileStatus(.claudeMd), in: ctrl)
    palette.render.selected = statusIdx
    palette.render.onActivate()
    palette.render.onActivate()  // setTrust がトリガーで失敗
    XCTAssertNotNil(ctrl.detailError, "信頼保存失敗で detailError を表示")
    palette.render.onLeft()
    XCTAssertNil(ctrl.detailError, "一覧へ戻ると detailError がクリアされる")
  }

  /// 運転中 DB 破損で方針変更が失敗し `configStore.isAvailable == false` になったとき、
  /// `snapshot.isConfigAvailable` も同期され DB 利用不可行・全行操作抑止へ切り替わる。
  func testRuntimeDbCorruptionUpdatesSnapshotAvailabilityOnOverview() throws {
    let folder = TestScratch.caseDir.appendingPathComponent(
      "shared-corrupt/config", isDirectory: true)
    let seed = HarnessConfigStore.open(folder: folder)
    seed.close()
    let dbFile = folder.appendingPathComponent("db.sqlite")
    let raw = try SQLiteDatabase(url: dbFile)
    try raw.exec("PRAGMA journal_mode = DELETE; PRAGMA cache_size = 0;")
    let loaded = try HarnessConfigDatabase.verifyAndLoadInitial(raw)
    let store = HarnessConfigStore(
      opening: .opened(.init(database: HarnessConfigDatabase(raw), initialState: loaded)))
    defer { store.close() }

    let repoDir = try makeDir("shared-corrupt-repo", git: true)
    let (palette, ctrl) = try openSharedRules(context: makeContext(store: store, dir: repoDir))

    let size =
      (try FileManager.default.attributesOfItem(atPath: dbFile.path)[.size] as? Int) ?? 4096
    let handle = try FileHandle(forUpdating: dbFile)
    try handle.seek(toOffset: 0)
    try handle.write(contentsOf: Data(repeating: 0xFF, count: size))
    try handle.close()
    try raw.exec("PRAGMA shrink_memory;")

    let policyIdx = try rowIndex(of: .cliPolicy(file: .claudeMd, agent: .claude), in: ctrl)
    palette.render.selected = policyIdx
    palette.render.onActivate()
    XCTAssertFalse(store.isAvailable, "前提: 破損で DB が利用不可になった")

    XCTAssertFalse(ctrl.snapshot.isConfigAvailable, "DB 破損後は snapshot も利用不可へ同期される")
    XCTAssertFalse(ctrl.configSnapshot.isAvailable, "configSnapshot も同時に利用不可へ同期される")
    let updatedPolicyIdx = try rowIndex(
      of: .cliPolicy(file: .claudeMd, agent: .claude), in: ctrl)
    XCTAssertFalse(palette.render.rows[updatedPolicyIdx].enabled, "DB 破損後は全 CLI 行が無効化される")
  }
}
