import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAdaptersSubpaletteTests {
  func testDetailSegmentsIndicatorsTapAndSameKindRetapPreservesState() throws {
    let env = try makeEnv()
    defer { env.configStore.close() }
    let palette = env.palette

    _ = try Support.seedManagedBinary(
      in: env.adaptersDir, seed: .init(kind: .claude, version: "1.0.0"))
    env.coordinator.applyPreviewState(
      registrySnapshot: makeSnapshot(), activeOperationKinds: [.codex])

    palette.openHarnessAdapters(focusing: .claude)
    let ctrl = try XCTUnwrap(palette.activeSubpalette as? HarnessAdaptersSubpaletteController)
    XCTAssertEqual(palette.render.segments.map(\.label), ["claude", "codex", "agy"])
    XCTAssertEqual(palette.render.segments.map(\.active), [true, false, false])
    XCTAssertEqual(
      palette.render.segments.map(\.indicator), [.saved, .dirty, .none],
      "利用可能=.saved、操作進行中=.dirty、未利用可能=.none")

    env.coordinator.applyPreviewState(
      registrySnapshot: makeSnapshot(), activeOperationKinds: [.claude])
    XCTAssertEqual(palette.render.segments.map(\.indicator), [.dirty, .none, .none])
    env.coordinator.applyPreviewState(registrySnapshot: makeSnapshot())

    palette.render.onTapSegment(-1)
    palette.render.onTapSegment(99)
    XCTAssertEqual(ctrl.page, .detail(.claude), "範囲外セグメントタップは無視")

    palette.render.onTapSegment(1)
    XCTAssertEqual(ctrl.page, .detail(.codex))
    XCTAssertEqual(palette.render.segments.map(\.active), [false, true, false])

    let copyIdx = try XCTUnwrap(
      ctrl.detailRows.firstIndex {
        if case .copyManualGuide = $0 { return true }
        return false
      })
    palette.render.selected = copyIdx
    palette.render.onActivate()
    XCTAssertEqual(ctrl.copiedGuideText, "npm install -g @openai/codex-acp@1.0.0")

    palette.render.onTapSegment(1)
    XCTAssertEqual(ctrl.page, .detail(.codex))
    XCTAssertEqual(
      ctrl.copiedGuideText, "npm install -g @openai/codex-acp@1.0.0",
      "同一 CLI 再タップでコピー済み表示をリセットしない")
    XCTAssertEqual(palette.render.selected, copyIdx, "同一 CLI 再タップで選択位置をリセットしない")

    palette.render.onTapSegment(2)
    XCTAssertEqual(ctrl.page, .detail(.agy))
    XCTAssertNil(ctrl.copiedGuideText)
  }

  func testDetailErrorPriorityAndNoticeSuppression() throws {
    let env = try makeEnv()
    defer { env.configStore.close() }
    let l10n = LocalizationStore(language: .ja)
    let installedV1 = HarnessSemVer(major: 1, minor: 0, patch: 0)
    let failedEntrySnap = HarnessRegistrySnapshot(
      schemaVersion: "1", fetchedAt: Date(),
      entries: [.claude: .failure(.missingRegistryEntry("claude-acp"))])
    env.coordinator.applyPreviewState(
      registrySnapshot: failedEntrySnap,
      registryError: .networkError("offline"),
      errorByKind: [.claude: .httpError(statusCode: 503)],
      noticeByKind: [.claude: .installed(installedV1, autoRetried: false)])

    let realErrors: [(HarnessManagedAdapterState, HarnessAdapterError)] = [
      (
        .corrupt(.corruptManagedAdapter(.claude, "broken")),
        .corruptManagedAdapter(.claude, "broken")
      ),
      (.notInstalled, .missingNodeRuntime(.claude)),
      (.notInstalled, .invalidCustomCommand(.claude, "unclosed")),
    ]
    let opFormatted = HarnessAdapterPresentation.formattedError(
      .httpError(statusCode: 503), l10n: l10n)
    for (managed, err) in realErrors {
      let built = buildClaudeDetail(
        managed: managed, error: err, coordinator: env.coordinator, l10n: l10n)
      XCTAssertEqual(
        errorBannerLabels(in: built),
        [HarnessAdapterPresentation.formattedError(err, l10n: l10n), opFormatted],
        "実解決エラー \(err) と操作エラーを 2 軸併記する")
      XCTAssertFalse(built.kinds.contains(.noticeBanner), "実解決エラー顕在時は完了通知を抑止: \(err)")
    }

    verifyDualAxisRegistryAndDeduplication(
      failedEntrySnap: failedEntrySnap, coordinator: env.coordinator, l10n: l10n)

    env.coordinator.applyPreviewState(
      registrySnapshot: failedEntrySnap, registryError: .networkError("offline"),
      errorByKind: [.claude: .httpError(statusCode: 503)],
      noticeByKind: [.claude: .installed(installedV1, autoRetried: false)])
    let opBuilt = buildClaudeDetail(
      managed: .notInstalled, error: .adapterNotInstalled(.claude),
      coordinator: env.coordinator, l10n: l10n)
    XCTAssertEqual(errorBannerLabels(in: opBuilt), [opFormatted])
    XCTAssertTrue(opBuilt.kinds.contains(.noticeBanner), "未導入のみでは完了通知を抑止しない")

    env.coordinator.applyPreviewState(
      registrySnapshot: failedEntrySnap, registryError: .networkError("offline"))
    let regBuilt = buildClaudeDetail(
      managed: .notInstalled, error: .adapterNotInstalled(.claude),
      coordinator: env.coordinator, l10n: l10n)
    XCTAssertEqual(
      errorBannerLabels(in: regBuilt),
      [HarnessAdapterPresentation.formattedError(.networkError("offline"), l10n: l10n)])

    env.coordinator.applyPreviewState(registrySnapshot: failedEntrySnap)
    let entryBuilt = buildClaudeDetail(
      managed: .notInstalled, error: .adapterNotInstalled(.claude),
      coordinator: env.coordinator, l10n: l10n)
    XCTAssertEqual(
      errorBannerLabels(in: entryBuilt),
      [HarnessAdapterPresentation.formattedError(.missingRegistryEntry("claude-acp"), l10n: l10n)])
  }

  private func verifyDualAxisRegistryAndDeduplication(
    failedEntrySnap: HarnessRegistrySnapshot,
    coordinator: HarnessAdapterCoordinator,
    l10n: LocalizationStore
  ) {
    let corruptErr = HarnessAdapterError.corruptManagedAdapter(.claude, "broken")
    coordinator.applyPreviewState(
      registrySnapshot: failedEntrySnap, registryError: .networkError("offline"))
    let corruptWithReg = buildClaudeDetail(
      managed: .corrupt(corruptErr), error: corruptErr, coordinator: coordinator, l10n: l10n)
    XCTAssertEqual(
      errorBannerLabels(in: corruptWithReg),
      [
        HarnessAdapterPresentation.formattedError(corruptErr, l10n: l10n),
        HarnessAdapterPresentation.formattedError(.networkError("offline"), l10n: l10n),
      ],
      "破損エラーと Registry 全体エラーを 2 行併記する")

    let symlinkErr = HarnessAdapterError.unsafeManagedPath("symlink")
    coordinator.applyPreviewState(errorByKind: [.claude: symlinkErr])
    let sameAxisBuilt = buildClaudeDetail(
      managed: .corrupt(symlinkErr), error: symlinkErr, coordinator: coordinator, l10n: l10n)
    XCTAssertEqual(
      errorBannerLabels(in: sameAxisBuilt),
      [HarnessAdapterPresentation.formattedError(symlinkErr, l10n: l10n)],
      "2 軸が同一エラー値のときは 1 行へ重複排除する")
  }

  private func errorBannerLabels(in built: HarnessAdapterRows.DetailBuildResult) -> [String] {
    zip(built.kinds, built.items).compactMap { kind, item in
      kind == .errorBanner ? item.label : nil
    }
  }

  private func buildClaudeDetail(
    managed: HarnessManagedAdapterState,
    error: HarnessAdapterError,
    coordinator: HarnessAdapterCoordinator,
    l10n: LocalizationStore
  ) -> HarnessAdapterRows.DetailBuildResult {
    let status = HarnessAdapterStatus(
      kind: .claude, customCommand: nil, managedState: managed, detectedPath: nil,
      nodeToolchain: .init(node: nil, npm: nil), resolution: .failed(error), updateState: nil)
    return HarnessAdapterRows.buildDetail(
      .init(
        kind: .claude, status: status, globalSettings: SettingsLayer(),
        workspaceOverrides: SettingsLayer(), coordinator: coordinator,
        copiedGuideText: nil, l10n: l10n))
  }

  func testResultConsumptionOnLeaveAndAutoExpiryOnAvailability() throws {
    let gateBox = LockedBox<AsyncGate?>(nil)
    let failTransport = StubHarnessAdapterHTTPTransport(download: { _, _, _, _ in
      if let gate = gateBox.get() {
        _ = await gate.wait(resumeOnCancel: false)
      }
      throw HarnessAdapterError.httpError(statusCode: 500)
    })
    let env = try makeEnv(transport: failTransport)
    defer {
      gateBox.get()?.release()
      env.configStore.close()
    }
    let palette = env.palette
    let v1 = HarnessSemVer(major: 1, minor: 0, patch: 0)

    env.coordinator.applyPreviewState(
      errorByKind: [.claude: .httpError(statusCode: 502), .codex: .httpError(statusCode: 503)],
      noticeByKind: [
        .claude: .installed(v1, autoRetried: false),
        .codex: .uninstalled(autoRetried: false),
        .agy: .cancelled,
      ])
    palette.openHarnessAdapters(focusing: .claude)
    let ctrl = try XCTUnwrap(palette.activeSubpalette as? HarnessAdaptersSubpaletteController)

    palette.render.selected = try XCTUnwrap(ctrl.detailRows.firstIndex(of: .editCustomCommand))
    XCTAssertTrue(palette.render.onRight())
    XCTAssertEqual(ctrl.page, .customCommand(.claude))
    XCTAssertNotNil(env.coordinator.errorByKind[.claude], "3 段目遷移では操作エラーを保持")
    XCTAssertNotNil(env.coordinator.noticeByKind[.claude], "3 段目遷移では完了通知を保持")
    palette.render.onEscape()
    XCTAssertNotNil(env.coordinator.errorByKind[.claude])

    XCTAssertTrue(palette.render.onTab(), "別 CLI (.codex) へ離脱すると .claude の結果を消費")
    XCTAssertNil(env.coordinator.errorByKind[.claude])
    XCTAssertNil(env.coordinator.noticeByKind[.claude])
    XCTAssertNotNil(env.coordinator.errorByKind[.codex], "遷移先自身の結果はまだ残る")

    palette.render.onLeft()
    XCTAssertEqual(ctrl.page, .list)
    XCTAssertNil(env.coordinator.errorByKind[.codex], "一覧復帰で .codex の結果を消費")
    XCTAssertNil(env.coordinator.noticeByKind[.codex])

    palette.openHarnessAdapters(focusing: .agy)
    palette.dismissFromSubpalette()
    XCTAssertNil(env.coordinator.noticeByKind[.agy], "willLeave() 離脱で詳細面の完了通知を消費")

    try verifyInstallErrorAutoExpiryVsAvailableFailure(env: env, gateBox: gateBox)
  }

  func makeReopenedPalette(env: Env) -> SettingsPaletteModel {
    let ctx = HarnessSettingsContext(
      configStore: env.configStore, workspaceId: UUID(), workspaceName: "main",
      repositoryTarget: nil,
      adapterResolver: env.resolver, adapterCoordinator: env.coordinator)
    return SettingsPaletteModel(
      values: ScopedSettingsValues(scope: .global, global: SettingsLayer()),
      fontNames: ["Menlo"], agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: .ja), harnessContext: ctx)
  }

  private func verifyInstallErrorAutoExpiryVsAvailableFailure(
    env: Env, gateBox: LockedBox<AsyncGate?>
  ) throws {
    env.coordinator.applyPreviewState(registrySnapshot: makeSnapshot(claudeVer: "2.0.0"))

    let gate1 = AsyncGate()
    gateBox.set(gate1)
    defer { gate1.release() }
    let palette1 = makeReopenedPalette(env: env)
    palette1.openHarnessAdapters(focusing: .claude)
    let ctrl1 = try XCTUnwrap(palette1.activeSubpalette as? HarnessAdaptersSubpaletteController)
    palette1.render.selected = try XCTUnwrap(ctrl1.detailRows.firstIndex(of: .install))
    palette1.render.onActivate()
    pumpMain(until: { gate1.hasEntered }, "未利用可能時 install 開始")
    palette1.dismissFromSubpalette()
    gate1.release()
    pumpMain(until: { !env.coordinator.isOperationActive(for: .claude) }, "閉鎖中 install 失敗完了")
    XCTAssertEqual(env.coordinator.errorByKind[.claude], .httpError(statusCode: 500))

    let reopened1 = makeReopenedPalette(env: env)
    reopened1.openHarnessAdapters(focusing: nil)
    XCTAssertEqual(env.coordinator.errorByKind[.claude], .httpError(statusCode: 500))
    reopened1.dismissFromSubpalette()

    _ = try Support.makeExecutable(in: env.pathDir, name: "claude-agent-acp")
    let reopened2 = makeReopenedPalette(env: env)
    reopened2.openHarnessAdapters(focusing: nil)
    XCTAssertNil(env.coordinator.errorByKind[.claude], "利用可能復帰で未利用可能時 install 失敗が自動失効")
    reopened2.dismissFromSubpalette()

    let gate2 = AsyncGate()
    gateBox.set(gate2)
    defer { gate2.release() }
    let palette2 = makeReopenedPalette(env: env)
    palette2.openHarnessAdapters(focusing: .claude)
    let ctrl2 = try XCTUnwrap(palette2.activeSubpalette as? HarnessAdaptersSubpaletteController)
    palette2.render.selected = try XCTUnwrap(ctrl2.detailRows.firstIndex(of: .install))
    palette2.render.onActivate()
    pumpMain(until: { gate2.hasEntered }, "利用可能済み install 開始")
    palette2.dismissFromSubpalette()
    gate2.release()
    pumpMain(until: { !env.coordinator.isOperationActive(for: .claude) }, "利用可能済み install 失敗")
    XCTAssertEqual(env.coordinator.errorByKind[.claude], .httpError(statusCode: 500))
    let reopened3 = makeReopenedPalette(env: env)
    reopened3.openHarnessAdapters(focusing: nil)
    XCTAssertEqual(
      env.coordinator.errorByKind[.claude], .httpError(statusCode: 500),
      "対の検証: 利用可能済み時の操作失敗は自動失効させない")
  }

  func testFetchedRegistryPerEntryFailureShowsRecheckAndOmitsUncheckedNote() throws {
    let env = try makeEnv()
    defer { env.configStore.close() }
    let palette = env.palette
    let l10n = LocalizationStore(language: .ja)

    palette.openHarnessAdapters(focusing: .claude)
    let ctrl = try XCTUnwrap(palette.activeSubpalette as? HarnessAdaptersSubpaletteController)
    let uncheckedRowIdx = try XCTUnwrap(ctrl.detailRows.firstIndex(of: .fetchRegistry))
    XCTAssertEqual(palette.render.rows[uncheckedRowIdx].label, l10n.string(.harnessAdapterRegCheck))
    XCTAssertEqual(
      palette.render.rows[uncheckedRowIdx].detail, l10n.string(.harnessAdapterRegCheckDetail))
    XCTAssertTrue(
      ctrl.detailInfo?.manualNotes.contains(l10n.string(.harnessAdapterManualUncheckedNote)) == true
    )

    let fetchedAt = Date(timeIntervalSinceNow: -120)
    let failedSnap = HarnessRegistrySnapshot(
      schemaVersion: "1", fetchedAt: fetchedAt,
      entries: [
        .claude: .failure(.missingRegistryEntry("claude-acp")),
        .codex: .failure(.unsupportedPlatform("x86_64")),
      ])
    env.coordinator.applyPreviewState(registrySnapshot: failedSnap)

    for kind: HarnessAgentKind in [.claude, .codex] {
      palette.openHarnessAdapters(focusing: kind)
      XCTAssertTrue(ctrl.detailRows.contains(.errorBanner))
      XCTAssertFalse(ctrl.detailRows.contains(.install))
      XCTAssertFalse(ctrl.detailRows.contains(.update))
      let recheckIdx = try XCTUnwrap(ctrl.detailRows.firstIndex(of: .fetchRegistry))
      XCTAssertEqual(
        palette.render.rows[recheckIdx].label, l10n.string(.harnessAdapterRegRecheck),
        "取得済み個別失敗では再確認ラベルを使う: \(kind)")
      XCTAssertNotEqual(
        palette.render.rows[recheckIdx].detail, l10n.string(.harnessAdapterRegCheckDetail))
      XCTAssertFalse(
        (palette.render.rows[recheckIdx].detail ?? "").isEmpty, "最終確認時刻が付く: \(kind)")
      XCTAssertFalse(
        ctrl.detailInfo?.manualNotes.contains(l10n.string(.harnessAdapterManualUncheckedNote))
          ?? true,
        "取得済み個別失敗では manualNotes に未確認注記を混ぜない: \(kind)")
    }
  }

  func testRuntimeMutationFalloffRebuildsDetailWithBannerAndDisabledRows() throws {
    let canMutate = LockedBox(true)
    let env = try makeEnv(canMutateAdapters: { canMutate.get() })
    defer { env.configStore.close() }
    _ = try Support.seedManagedBinary(
      in: env.adaptersDir, seed: .init(kind: .claude, version: "1.0.0"))
    env.coordinator.applyPreviewState(registrySnapshot: makeSnapshot(claudeVer: "2.0.0"))
    let palette = env.palette

    for (kind, row): (HarnessAgentKind, HarnessAdapterRows.DetailRowKind) in [
      (.claude, .update), (.claude, .uninstall), (.codex, .install),
    ] {
      canMutate.set(true)
      palette.openHarnessAdapters(focusing: kind)
      let ctrl = try XCTUnwrap(palette.activeSubpalette as? HarnessAdaptersSubpaletteController)
      let targetIdx = try XCTUnwrap(ctrl.detailRows.firstIndex(of: row))
      XCTAssertTrue(palette.render.rows[targetIdx].enabled, "転落前は \(row) が活性")
      XCTAssertNotEqual(ctrl.detailRows.first, .errorBanner)

      canMutate.set(false)
      palette.render.selected = targetIdx
      palette.render.onActivate()
      XCTAssertFalse(env.coordinator.hasActiveOperations, "転落後は \(row) を起動しない")
      XCTAssertEqual(ctrl.detailRows.first, .errorBanner, "即座に再描画して理由バナーを表示する")
      XCTAssertTrue(palette.render.rows[0].failure)
      let rebuiltIdx = try XCTUnwrap(ctrl.detailRows.firstIndex(of: row))
      XCTAssertFalse(palette.render.rows[rebuiltIdx].enabled, "再描画後に \(row) が非活性へ収束")
    }
  }
}
