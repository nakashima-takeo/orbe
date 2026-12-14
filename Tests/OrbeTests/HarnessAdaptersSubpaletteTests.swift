import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 「ACP アダプタ」サブパレット（`HarnessAdaptersSubpaletteController` / `HarnessAdapterRows`）の
/// 3 段ドリル遷移・キーボード契約・`enabled: false` に `customContent` 非使用・無反応選択行排除・
/// 稼働中削除ガイダンス・`.corrupt` 一括削除と安全境界・閉鎖越しの継続復帰を守る。
///
/// 壊れると何が起きるか: 未導入空状態から該当 CLI 詳細へ直行できない、`.aheadOfRegistry` や異常配置で
/// 無反応の選択可能行や `PaletteCard` 減光衝突が生じる、稼働中削除の案内が抜ける、骨格シンボリックリンク異常で
/// 外部原本を誤削除する、またはパレットを閉じた瞬間にダウンロードが破棄される。
@MainActor
final class HarnessAdaptersSubpaletteTests: OrbeTestCase {
  typealias Support = HarnessAdapterTestSupport
  typealias TarGz = HarnessAdapterTarGzBuilder

  struct Env {
    let rootDir: URL
    let adaptersDir: URL
    let pathDir: URL
    let configStore: HarnessConfigStore
    let resolver: HarnessAdapterResolver
    let coordinator: HarnessAdapterCoordinator
    let palette: SettingsPaletteModel
  }

  func makeEnv(
    transport: (any HarnessAdapterHTTPTransport)? = nil,
    isKindInUse: @escaping @MainActor @Sendable (HarnessAgentKind) -> Bool = { _ in false },
    canMutateAdapters: @escaping @MainActor @Sendable () -> Bool = { true },
    copyToClipboard: @escaping (String) -> Void = { _ in }
  ) throws -> Env {
    let rootDir = TestScratch.caseDir.appendingPathComponent(
      "sub-\(UUID().uuidString)", isDirectory: true)
    let adaptersDir = rootDir.appendingPathComponent("adapters", isDirectory: true)
    let pathDir = rootDir.appendingPathComponent("bin", isDirectory: true)
    try FileManager.default.createDirectory(at: adaptersDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: pathDir, withIntermediateDirectories: true)

    let manager = Support.makeTestAdapterManager(
      adaptersFolder: { adaptersDir }, transport: transport, pathProvider: { pathDir.path },
      isKindInUse: isKindInUse, canMutateAdapters: canMutateAdapters)
    let coord = HarnessAdapterCoordinator(manager: manager)
    let resolver = HarnessAdapterResolver(
      adaptersFolder: { adaptersDir }, pathProvider: { pathDir.path })
    let store = HarnessConfigStore.open()
    let ctx = HarnessSettingsContext(
      configStore: store, workspaceId: UUID(), workspaceName: "main",
      workspaceRootPath: rootDir.path, tabCwd: rootDir.path, repositoryTarget: nil,
      adapterResolver: resolver, adapterCoordinator: coord, copyToClipboard: copyToClipboard)
    let palette = SettingsPaletteModel(
      values: ScopedSettingsValues(scope: .global, global: SettingsLayer()),
      fontNames: ["Menlo"], agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: .ja), harnessContext: ctx)
    return Env(
      rootDir: rootDir, adaptersDir: adaptersDir, pathDir: pathDir, configStore: store,
      resolver: resolver, coordinator: coord, palette: palette)
  }

  func makeSnapshot(
    claudeVer: String = "1.0.0",
    claudeNPX: Bool = false
  ) -> HarnessRegistrySnapshot {
    let sha = String(repeating: "a", count: 64)
    let claude =
      claudeNPX
      ? Support.makeNPXEntry(kind: .claude, version: claudeVer, packageName: "@anthropic/claude")
      : Support.makeBinaryEntry(kind: .claude, version: claudeVer, sha256: sha)
    let codex = Support.makeNPXEntry(
      kind: .codex, version: "1.0.0", packageName: "@openai/codex-acp")
    let agy = Support.makeBinaryEntry(kind: .agy, version: "1.0.0", sha256: sha)
    return HarnessRegistrySnapshot(
      schemaVersion: "1", fetchedAt: Date(),
      entries: [.claude: .success(claude), .codex: .success(codex), .agy: .success(agy)])
  }

  /// 3 階層ドリル・`Tab`/`⇧Tab`・`←`/`Esc` 階層復帰・`openHarnessAdapters(focusing:)` 直接遷移と、
  /// 開封・入場・遷移で外部通信が一切発生しないことを守る。
  /// 前提: `fetchRegistry()` は呼出直後に同期で `isFetchingRegistry` / `hasPendingWork` を立てる。
  /// 経路を非同期遅延起動へ変えた場合は本テストの無通信検証を確かめ直すこと。
  func testThreeLevelNavigationAndZeroNetwork() throws {
    let fetchCalls = LockedBox(0)
    let transport = StubHarnessAdapterHTTPTransport(fetch: { _, _ in
      fetchCalls.mutate { $0 += 1 }
      throw HarnessAdapterError.networkBlockedInTest
    })
    let env = try makeEnv(transport: transport)
    defer { env.configStore.close() }
    let palette = env.palette

    // 1. focusing: nil は一覧先頭（.claude）へ開き、同期確定状態でも通信・待機タスクゼロ。
    palette.openHarnessAdapters(focusing: nil)
    let ctrl = try XCTUnwrap(palette.activeSubpalette as? HarnessAdaptersSubpaletteController)
    XCTAssertEqual(ctrl.page, .list)
    XCTAssertEqual(palette.render.selected, ctrl.listRows.firstIndex(of: .adapter(.claude)))
    assertCoordinatorIdleWithoutNetwork(env.coordinator, fetchCalls: fetchCalls)

    // 2. 既開のまま focusing: .agy で同一コントローラが詳細へ直接遷移。
    palette.openHarnessAdapters(focusing: .agy)
    XCTAssertTrue(palette.activeSubpalette === ctrl)
    XCTAssertEqual(ctrl.page, .detail(.agy))
    XCTAssertTrue(palette.render.rows[palette.render.selected].enabled)

    // 3. Tab / ⇧Tab で CLI 循環。
    XCTAssertTrue(palette.render.onTab())
    XCTAssertEqual(ctrl.page, .detail(.claude))
    XCTAssertTrue(palette.render.onBacktab())
    XCTAssertEqual(ctrl.page, .detail(.agy))

    // 4. 詳細 → 3 段目カスタムコマンド → Esc で詳細へ → ← で一覧の該当 CLI へ → Esc で root へ。
    palette.render.selected = try XCTUnwrap(ctrl.detailRows.firstIndex(of: .editCustomCommand))
    XCTAssertTrue(palette.render.onRight())
    XCTAssertEqual(ctrl.page, .customCommand(.agy))

    palette.render.onEscape()
    XCTAssertEqual(ctrl.page, .detail(.agy))
    XCTAssertEqual(palette.render.selected, ctrl.detailRows.firstIndex(of: .editCustomCommand))

    palette.render.onLeft()
    XCTAssertEqual(ctrl.page, .list)
    XCTAssertEqual(palette.render.selected, ctrl.listRows.firstIndex(of: .adapter(.agy)))

    palette.render.onEscape()
    XCTAssertNil(palette.activeSubpalette)
    XCTAssertEqual(
      palette.render.selected, palette.rootRowIndex(for: .subpalette(.harnessAdapters)))
    assertCoordinatorIdleWithoutNetwork(env.coordinator, fetchCalls: fetchCalls)
    nextTurn()
    XCTAssertEqual(fetchCalls.get(), 0, "次ターン経過後も明示操作なしで外部通信しない")
    XCTAssertFalse(env.coordinator.hasPendingWork)
  }

  private func assertCoordinatorIdleWithoutNetwork(
    _ coordinator: HarnessAdapterCoordinator,
    fetchCalls: LockedBox<Int>,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    XCTAssertFalse(coordinator.isFetchingRegistry, file: file, line: line)
    XCTAssertFalse(coordinator.hasPendingWork, file: file, line: line)
    XCTAssertFalse(coordinator.manager.hasActiveTasks, file: file, line: line)
    XCTAssertNil(coordinator.registrySnapshot, file: file, line: line)
    XCTAssertNil(coordinator.registryError, file: file, line: line)
    XCTAssertEqual(fetchCalls.get(), 0, file: file, line: line)
  }

  /// 全状態（`.aheadOfRegistry` / `.unsafeManagedPath` / `.ioFailure` / 進行中 / 破損 / 更新）で
  /// `enabled == false` 行に `customContent` を一切使わず、無反応選択可能行を出さないことを守る。
  func testDetailRowInvariantsAcrossStates() throws {
    let env = try makeEnv()
    defer { env.configStore.close() }
    let palette = env.palette
    let l10n = LocalizationStore(language: .ja)

    // 1. 導入版 > Registry 版（.aheadOfRegistry）: 主操作なし・注意行あり・enabled:false に customContent なし。
    _ = try Support.seedManagedBinary(
      in: env.adaptersDir, seed: .init(kind: .claude, version: "2.0.0"))
    env.coordinator.applyPreviewState(registrySnapshot: makeSnapshot(claudeVer: "1.0.0"))
    palette.openHarnessAdapters(focusing: .claude)
    let ctrl = try XCTUnwrap(palette.activeSubpalette as? HarnessAdaptersSubpaletteController)
    assertNoDisabledCustomContent(in: palette.render.rows)
    XCTAssertFalse(ctrl.detailRows.contains(.install), ".aheadOfRegistry では install 行を出さない")
    XCTAssertFalse(ctrl.detailRows.contains(.update), ".aheadOfRegistry では update 行を出さない")
    XCTAssertTrue(ctrl.detailRows.contains(.uninstall), "管理導入ありなら削除行は出る")
    XCTAssertNotNil(palette.render.customBody, "内訳・手動案内は customBody カードへ投影する")
    XCTAssertFalse(palette.render.isCustomBodyOnly, "rows 併存面では customBodyFocusesCard 手動指定不要")
    XCTAssertTrue(
      ctrl.detailInfo?.breakdownNotes.contains { $0.contains("更新・ダウングレード対象外") } == true)

    // 2. .corrupt 3 種（.unsafeManagedPath / .ioFailure / .corruptManagedAdapter）と .updateAvailable。
    verifyCorruptDetailRows(coordinator: env.coordinator, l10n: l10n)
    verifyUpdateAndInProgressDetailRows(env: env, ctrl: ctrl)
  }

  private func verifyCorruptDetailRows(
    coordinator: HarnessAdapterCoordinator, l10n: LocalizationStore
  ) {
    let cases: [(HarnessAdapterError, Bool)] = [
      (.unsafeManagedPath("symlink"), false),
      (.ioFailure("EACCES"), false),
      (.corruptManagedAdapter(.codex, "broken"), true),
    ]
    for (error, expectsInstall) in cases {
      let status = HarnessAdapterStatus(
        kind: .codex, customCommand: nil, managedState: .corrupt(error),
        detectedPath: nil, nodeToolchain: .init(node: nil, npm: nil),
        activeSource: nil, updateState: nil, resolutionError: error)
      let built = HarnessAdapterRows.buildDetail(
        .init(
          kind: .codex, status: status, globalSettings: SettingsLayer(),
          workspaceOverrides: SettingsLayer(), coordinator: coordinator,
          copiedGuideText: nil, l10n: l10n))
      assertNoDisabledCustomContent(in: built.items)
      XCTAssertEqual(built.kinds.contains(.install), expectsInstall, "\(error)")
      XCTAssertFalse(built.kinds.contains(.update))
      XCTAssertTrue(built.kinds.contains(.uninstall))
      XCTAssertTrue(built.kinds.contains(.errorBanner))
    }
  }

  private func verifyUpdateAndInProgressDetailRows(
    env: Env, ctrl: HarnessAdaptersSubpaletteController
  ) {
    let palette = env.palette
    // 通常更新: .update 行を生成し事前案内注記なし。
    env.coordinator.applyPreviewState(
      registrySnapshot: makeSnapshot(claudeVer: "3.0.0", claudeNPX: false))
    assertNoDisabledCustomContent(in: palette.render.rows)
    XCTAssertTrue(ctrl.detailRows.contains(.update), "通常更新では .update 行を生成する")
    XCTAssertFalse(ctrl.detailRows.contains(.install))
    XCTAssertTrue(ctrl.detailInfo?.breakdownNotes.isEmpty == true)

    // binary → npx 更新: 失敗確定の .update 行を出さず内訳カードへ削除→再導入の事前案内を出す。
    env.coordinator.applyPreviewState(
      registrySnapshot: makeSnapshot(claudeVer: "3.0.0", claudeNPX: true))
    assertNoDisabledCustomContent(in: palette.render.rows)
    XCTAssertFalse(ctrl.detailRows.contains(.update), "binary → npx 更新では .update 行を出さない")
    XCTAssertFalse(ctrl.detailRows.contains(.install))
    XCTAssertTrue(ctrl.detailRows.contains(.uninstall))
    XCTAssertTrue(
      ctrl.detailInfo?.breakdownNotes.contains { $0.contains("binary") && $0.contains("npx") }
        == true)

    // 操作進行中: 進捗キャンセル行（enabled:true）＋カスタム編集行のみ、削除・導入行なし。
    env.coordinator.applyPreviewState(
      registrySnapshot: makeSnapshot(claudeVer: "1.0.0"),
      activeOperationKinds: [.claude],
      progressByKind: [
        .claude: HarnessAdapterProgress(
          kind: .claude, phase: .extracting(entriesProcessed: 5, totalEntries: nil))
      ])
    assertNoDisabledCustomContent(in: palette.render.rows)
    XCTAssertTrue(ctrl.detailRows.contains(.cancelOperation))
    XCTAssertFalse(ctrl.detailRows.contains(.install))
    XCTAssertFalse(ctrl.detailRows.contains(.uninstall))
  }

  func assertNoDisabledCustomContent(
    in rows: [PaletteModel.RowItem],
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    for row in rows where !row.enabled {
      XCTAssertNil(
        row.customContent, "enabled: false 行に customContent を使わない: \(row.label)",
        file: file, line: line)
    }
  }

  /// 稼働中セッション削除ガイダンス、`.corrupt` 一括削除（通常破損の撤去回復 vs 骨格 symlink 異常の
  /// 原本保護＋エラーバナー着地）、および手動コピー行のクリップボード書込を守る。
  func testInUseCorruptRemovalAndManualCopy() throws {
    var copied: [String] = []
    let inUse = LockedBox(true)
    let env = try makeEnv(
      isKindInUse: { _ in inUse.get() },
      copyToClipboard: { copied.append($0) })
    defer { env.configStore.close() }
    let palette = env.palette

    // 1. 稼働中（isKindInUse == true）の導入済み管理アダプタは削除行へ稼働中ガイダンスを出す。
    _ = try Support.seedManagedBinary(
      in: env.adaptersDir, seed: .init(kind: .claude, version: "1.0.0"))
    env.coordinator.applyPreviewState(registrySnapshot: makeSnapshot())
    palette.openHarnessAdapters(focusing: .claude)
    let ctrl = try XCTUnwrap(palette.activeSubpalette as? HarnessAdaptersSubpaletteController)
    let delIdx = try XCTUnwrap(ctrl.detailRows.firstIndex(of: .uninstall))
    XCTAssertTrue(palette.render.rows[delIdx].detail?.contains("稼働中") == true)

    // 2. 通常破損（.corruptManagedAdapter）で無修飾 ⌫ は誤削除せず、削除行 Enter で撤去・回復する。
    inUse.set(false)
    let badPointer = env.adaptersDir.appendingPathComponent("claude/current.json")
    try Data("{bad-json".utf8).write(to: badPointer)
    palette.openHarnessAdapters(focusing: .claude)
    XCTAssertTrue(ctrl.detailRows.contains(.install), "corruptManagedAdapter は修復導入行あり")
    let corruptDelIdx = try XCTUnwrap(ctrl.detailRows.firstIndex(of: .uninstall))
    palette.render.onDelete()
    nextTurn()
    XCTAssertFalse(env.coordinator.isOperationActive(for: .claude), "詳細面で無修飾 ⌫ は削除しない")
    palette.render.selected = corruptDelIdx
    palette.render.onActivate()
    pumpMain(until: { !env.coordinator.isOperationActive(for: .claude) }, "破損削除完了")
    XCTAssertEqual(env.coordinator.noticeByKind[.claude], .uninstalled(autoRetried: false))
    XCTAssertEqual(
      env.resolver.inspect(for: .claude, settings: EffectiveSettings(.init())).managedState,
      .notInstalled)

    // 3. 骨格 symlink 異常（.unsafeManagedPath）: 削除行の Enter で Persistence.uninstall へ委譲し、
    //    リンク先原本を一切削除せず .unsafeManagedPath エラーバナーへ着地する。
    let externalDir = env.rootDir.appendingPathComponent("outside-keep", isDirectory: true)
    try FileManager.default.createDirectory(at: externalDir, withIntermediateDirectories: true)
    let sentinel = externalDir.appendingPathComponent("precious.txt")
    try Data("keep".utf8).write(to: sentinel)
    try FileManager.default.createSymbolicLink(
      at: env.adaptersDir.appendingPathComponent("codex"), withDestinationURL: externalDir)

    palette.openHarnessAdapters(focusing: .codex)
    let symlinkDelIdx = try XCTUnwrap(ctrl.detailRows.firstIndex(of: .uninstall))
    palette.render.selected = symlinkDelIdx
    palette.render.onActivate()
    pumpMain(until: { !env.coordinator.isOperationActive(for: .codex) }, "symlink 削除拒否完了")
    XCTAssertTrue(FileManager.default.fileExists(atPath: sentinel.path), "外部原本を保護")
    if case .unsafeManagedPath = env.coordinator.errorByKind[.codex] {
      XCTAssertTrue(ctrl.detailRows.contains(.errorBanner))
    } else {
      XCTFail(
        ".unsafeManagedPath エラーを期待: \(String(describing: env.coordinator.errorByKind[.codex]))")
    }

    // 4. 手動導入コピー行（.npx）で Enter すると pinnedPackage コマンドがコピーされる。
    let copyIdx = try XCTUnwrap(
      ctrl.detailRows.firstIndex {
        if case .copyManualGuide = $0 { return true }
        return false
      })
    palette.render.selected = copyIdx
    palette.render.onActivate()
    XCTAssertEqual(copied, ["npm install -g @openai/codex-acp@1.0.0"])
    XCTAssertEqual(palette.render.selected, copyIdx)
  }

  /// 進行中にパレットを閉じても（`willLeave`）導入が中断されず継続し、再オープン時に結果が復元される。
  func testInstallContinuesAcrossPaletteClose() throws {
    let archive = TarGz.buildTarGz([
      TarGz.file("bin/claude-acp", content: Data("#!/bin/sh\nexit 0\n".utf8), mode: 0o755)
    ])
    let sha = Support.sha256Hex(archive)
    let gate = AsyncGate()
    let transport = StubHarnessAdapterHTTPTransport(download: { _, dest, _, _ in
      _ = await gate.wait(resumeOnCancel: false)
      try archive.write(to: dest)
      return Int64(archive.count)
    })
    let env = try makeEnv(transport: transport)
    defer {
      gate.release()
      env.configStore.close()
    }

    let entry = Support.makeBinaryEntry(
      kind: .claude, version: "1.0.0", archiveURL: "https://cdn.example.com/c.tar.gz",
      sha256: sha, cmd: "bin/claude-acp")
    env.coordinator.applyPreviewState(
      registrySnapshot: HarnessRegistrySnapshot(
        schemaVersion: "1", fetchedAt: Date(), entries: [.claude: .success(entry)]))

    env.palette.openHarnessAdapters(focusing: .claude)
    let ctrl1 = try XCTUnwrap(env.palette.activeSubpalette as? HarnessAdaptersSubpaletteController)
    env.palette.render.selected = try XCTUnwrap(ctrl1.detailRows.firstIndex(of: .install))
    env.palette.render.onActivate()
    pumpMain(until: { gate.hasEntered }, "導入開始")

    // パレットを離脱（willLeave）しても導入タスクはキャンセルされない。
    env.palette.dismissFromSubpalette()
    XCTAssertFalse(gate.wasCancelled, "パレット閉鎖で導入を中断しない")
    XCTAssertTrue(env.coordinator.isOperationActive(for: .claude))

    gate.release()
    pumpMain(until: { !env.coordinator.isOperationActive(for: .claude) }, "閉鎖中に導入完了")

    // 再オープンすると導入済み状態と完了通知が復元される。
    env.palette.openHarnessAdapters(focusing: .claude)
    let ctrl2 = try XCTUnwrap(env.palette.activeSubpalette as? HarnessAdaptersSubpaletteController)
    XCTAssertTrue(ctrl2.detailRows.contains(.noticeBanner))
    XCTAssertEqual(
      env.coordinator.noticeByKind[.claude],
      .installed(HarnessSemVer(major: 1, minor: 0, patch: 0), autoRetried: false))
  }
}
