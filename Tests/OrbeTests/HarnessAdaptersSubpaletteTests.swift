import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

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
      repositoryTarget: nil,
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

  func testThreeLevelNavigationAndZeroNetwork() throws {
    let fetchCalls = LockedBox(0)
    let transport = StubHarnessAdapterHTTPTransport(fetch: { _, _ in
      fetchCalls.mutate { $0 += 1 }
      throw HarnessAdapterError.networkBlockedInTest
    })
    let env = try makeEnv(transport: transport)
    defer { env.configStore.close() }
    let palette = env.palette

    palette.openHarnessAdapters(focusing: nil)
    let ctrl = try XCTUnwrap(palette.activeSubpalette as? HarnessAdaptersSubpaletteController)
    XCTAssertEqual(ctrl.page, .list)
    XCTAssertEqual(palette.render.selected, ctrl.listRows.firstIndex(of: .adapter(.claude)))
    assertCoordinatorIdleWithoutNetwork(env.coordinator, fetchCalls: fetchCalls)

    palette.openHarnessAdapters(focusing: .agy)
    XCTAssertTrue(palette.activeSubpalette === ctrl)
    XCTAssertEqual(ctrl.page, .detail(.agy))
    XCTAssertTrue(palette.render.rows[palette.render.selected].enabled)

    XCTAssertTrue(palette.render.onTab())
    XCTAssertEqual(ctrl.page, .detail(.claude))
    XCTAssertTrue(palette.render.onBacktab())
    XCTAssertEqual(ctrl.page, .detail(.agy))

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

  func testDetailRowInvariantsAcrossStates() throws {
    let env = try makeEnv()
    defer { env.configStore.close() }
    let palette = env.palette
    let l10n = LocalizationStore(language: .ja)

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
        resolution: .failed(error), updateState: nil)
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
    env.coordinator.applyPreviewState(
      registrySnapshot: makeSnapshot(claudeVer: "3.0.0", claudeNPX: false))
    assertNoDisabledCustomContent(in: palette.render.rows)
    XCTAssertTrue(ctrl.detailRows.contains(.update), "通常更新では .update 行を生成する")
    XCTAssertFalse(ctrl.detailRows.contains(.install))
    XCTAssertTrue(ctrl.detailInfo?.breakdownNotes.isEmpty == true)

    env.coordinator.applyPreviewState(
      registrySnapshot: makeSnapshot(claudeVer: "3.0.0", claudeNPX: true))
    assertNoDisabledCustomContent(in: palette.render.rows)
    XCTAssertFalse(ctrl.detailRows.contains(.update), "binary → npx 更新では .update 行を出さない")
    XCTAssertFalse(ctrl.detailRows.contains(.install))
    XCTAssertTrue(ctrl.detailRows.contains(.uninstall))
    XCTAssertTrue(
      ctrl.detailInfo?.breakdownNotes.contains { $0.contains("binary") && $0.contains("npx") }
        == true)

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

  func testInUseCorruptRemovalAndManualCopy() throws {
    var copied: [String] = []
    let inUse = LockedBox(true)
    let env = try makeEnv(
      isKindInUse: { _ in inUse.get() },
      copyToClipboard: { copied.append($0) })
    defer { env.configStore.close() }
    let palette = env.palette

    _ = try Support.seedManagedBinary(
      in: env.adaptersDir, seed: .init(kind: .claude, version: "1.0.0"))
    env.coordinator.applyPreviewState(registrySnapshot: makeSnapshot())
    palette.openHarnessAdapters(focusing: .claude)
    let ctrl = try XCTUnwrap(palette.activeSubpalette as? HarnessAdaptersSubpaletteController)
    let delIdx = try XCTUnwrap(ctrl.detailRows.firstIndex(of: .uninstall))
    XCTAssertTrue(palette.render.rows[delIdx].detail?.contains("稼働中") == true)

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
      env.resolver.inspect(
        for: .claude, settings: EffectiveSettings(.init()), installingKinds: []
      ).managedState,
      .notInstalled)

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

    env.palette.dismissFromSubpalette()
    XCTAssertFalse(gate.wasCancelled, "パレット閉鎖で導入を中断しない")
    XCTAssertTrue(env.coordinator.isOperationActive(for: .claude))

    gate.release()
    pumpMain(until: { !env.coordinator.isOperationActive(for: .claude) }, "閉鎖中に導入完了")

    env.palette.openHarnessAdapters(focusing: .claude)
    let ctrl2 = try XCTUnwrap(env.palette.activeSubpalette as? HarnessAdaptersSubpaletteController)
    XCTAssertTrue(ctrl2.detailRows.contains(.noticeBanner))
    XCTAssertEqual(
      env.coordinator.noticeByKind[.claude],
      .installed(HarnessSemVer(major: 1, minor: 0, patch: 0), autoRetried: false))
  }
}
