import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAdaptersSubpaletteTests {
  func testDetailScrollToTopOnTabSwitchAndBannerChangePreservesPositionOnCopyAndRetap() throws {
    let env = try makeEnv()
    defer { env.configStore.close() }
    let palette = env.palette
    let snap = makeSnapshot()
    env.coordinator.applyPreviewState(registrySnapshot: snap)

    palette.openHarnessAdapters(focusing: .claude)
    let ctrl = try XCTUnwrap(palette.activeSubpalette as? HarnessAdaptersSubpaletteController)
    XCTAssertEqual(palette.render.scrollEdgeRequest?.edge, .top, "詳細初回遷移で上端復帰")

    palette.render.jump(1)
    XCTAssertEqual(palette.render.scrollEdgeRequest?.edge, .bottom)
    XCTAssertTrue(palette.render.onTab())
    XCTAssertEqual(ctrl.page, .detail(.codex))
    XCTAssertEqual(palette.render.scrollEdgeRequest?.edge, .top, "別 CLI 切替で上端復帰")

    let copyIdx = try XCTUnwrap(
      ctrl.detailRows.firstIndex {
        if case .copyManualGuide = $0 { return true }
        return false
      })
    palette.render.selected = copyIdx
    palette.render.move(1)
    XCTAssertEqual(palette.render.scrollEdgeRequest?.edge, .customBodyTop)
    let beforeCopyToken = palette.render.scrollEdgeRequest?.token

    palette.render.onActivate()
    XCTAssertEqual(ctrl.copiedGuideText, "npm install -g @openai/codex-acp@1.0.0")
    XCTAssertEqual(palette.render.scrollEdgeRequest?.edge, .customBodyTop, "コピー押下で上端へ戻さない")
    XCTAssertEqual(palette.render.scrollEdgeRequest?.token, beforeCopyToken)

    palette.render.onTapSegment(1)
    XCTAssertEqual(palette.render.scrollEdgeRequest?.edge, .customBodyTop, "同一 CLI 再タップで上端へ戻さない")
    XCTAssertEqual(palette.render.scrollEdgeRequest?.token, beforeCopyToken)

    palette.openHarnessAdapters(focusing: .codex)
    XCTAssertEqual(palette.render.scrollEdgeRequest?.edge, .customBodyTop, "同一 CLI 再 focus で戻さない")

    palette.openHarnessAdapters(focusing: .agy)
    XCTAssertEqual(palette.render.scrollEdgeRequest?.edge, .top, "別 CLI 直接遷移で上端復帰")

    palette.render.jump(1)
    env.coordinator.applyPreviewState(
      registrySnapshot: snap, errorByKind: [.agy: .httpError(statusCode: 500)])
    XCTAssertEqual(palette.render.scrollEdgeRequest?.edge, .top, "先頭エラーバナー出現で上端復帰")

    palette.render.jump(1)
    let bottomBeforeSameBanner = palette.render.scrollEdgeRequest
    env.coordinator.applyPreviewState(
      registrySnapshot: snap,
      errorByKind: [.agy: .httpError(statusCode: 500), .claude: .httpError(statusCode: 502)])
    XCTAssertEqual(palette.render.scrollEdgeRequest, bottomBeforeSameBanner, "同一バナー維持時は上端復帰しない")

    env.coordinator.applyPreviewState(
      registrySnapshot: snap, errorByKind: [.agy: .httpError(statusCode: 503)])
    XCTAssertEqual(palette.render.scrollEdgeRequest?.edge, .top, "先頭バナー変化で上端復帰")
  }

  func testCustomCommandDirectLeaveConsumesViewedResultOnlyAndProtectsUnviewed() throws {
    let env = try makeEnv()
    defer { env.configStore.close() }
    let v1 = HarnessSemVer(major: 1, minor: 0, patch: 0)

    env.coordinator.applyPreviewState(
      errorByKind: [.claude: .httpError(statusCode: 500)],
      noticeByKind: [.claude: .installed(v1, autoRetried: false)])
    let p1 = makeReopenedPalette(env: env)
    try enterCustomCommand(kind: .claude, in: p1)
    p1.dismissFromSubpalette()
    XCTAssertNil(env.coordinator.errorByKind[.claude], "3 段目 willLeave で閲覧済みエラーを消費")
    XCTAssertNil(env.coordinator.noticeByKind[.claude], "3 段目 willLeave で閲覧済み通知を消費")

    env.coordinator.applyPreviewState(
      errorByKind: [.claude: .httpError(statusCode: 502)],
      noticeByKind: [.claude: .uninstalled(autoRetried: false)])
    let p2 = makeReopenedPalette(env: env)
    try enterCustomCommand(kind: .claude, in: p2)
    p2.openHarnessAdapters(focusing: .codex)
    XCTAssertNil(env.coordinator.errorByKind[.claude], "3 段目からの別 CLI 直接遷移で閲覧済みエラーを消費")
    XCTAssertNil(env.coordinator.noticeByKind[.claude], "3 段目からの別 CLI 直接遷移で閲覧済み通知を消費")
    p2.dismissFromSubpalette()

    env.coordinator.applyPreviewState()
    let p3 = makeReopenedPalette(env: env)
    try enterCustomCommand(kind: .claude, in: p3)
    env.coordinator.applyPreviewState(
      errorByKind: [.claude: .httpError(statusCode: 503)],
      noticeByKind: [.claude: .cancelled])
    p3.dismissFromSubpalette()
    XCTAssertEqual(
      env.coordinator.errorByKind[.claude], .httpError(statusCode: 503), "滞在中に着地した未確認エラーを保護")
    XCTAssertEqual(env.coordinator.noticeByKind[.claude], .cancelled, "滞在中に着地した未確認通知を保護")

    env.coordinator.applyPreviewState(
      errorByKind: [.claude: .httpError(statusCode: 500)],
      noticeByKind: [.claude: .uninstalled(autoRetried: false)])
    let p4 = makeReopenedPalette(env: env)
    try enterCustomCommand(kind: .claude, in: p4)
    env.coordinator.applyPreviewState(
      errorByKind: [.claude: .httpError(statusCode: 504)],
      noticeByKind: [.claude: .uninstalled(autoRetried: false)])
    p4.openHarnessAdapters(focusing: .codex)
    XCTAssertNil(env.coordinator.noticeByKind[.claude], "閲覧済みと一致する通知は消費する")
    XCTAssertEqual(
      env.coordinator.errorByKind[.claude], .httpError(statusCode: 504), "別値へ更新された未確認エラーは保護")
    p4.dismissFromSubpalette()
  }

  func testRegistryErrorConsumedAfterViewingAndProtectedWhenUnviewedInCustomCommand() throws {
    let env = try makeEnv()
    defer { env.configStore.close() }

    env.coordinator.applyPreviewState(registryError: .networkError("offline-list"))
    let p1 = makeReopenedPalette(env: env)
    p1.openHarnessAdapters(focusing: nil)
    let ctrl1 = try XCTUnwrap(p1.activeSubpalette as? HarnessAdaptersSubpaletteController)
    XCTAssertTrue(ctrl1.listRows.contains(.registryError))
    p1.openHarnessAdapters(focusing: .claude)
    XCTAssertEqual(env.coordinator.registryError, .networkError("offline-list"))
    p1.dismissFromSubpalette()
    XCTAssertNil(env.coordinator.registryError, "一覧・詳細で表示済みの registryError を willLeave で消費")

    env.coordinator.applyPreviewState(registryError: .httpError(statusCode: 502))
    let p2 = makeReopenedPalette(env: env)
    p2.openHarnessAdapters(focusing: .claude)
    p2.dismissFromSubpalette()
    XCTAssertNil(env.coordinator.registryError, "詳細で表示済みの registryError を willLeave で消費")

    let p3 = makeReopenedPalette(env: env)
    try enterCustomCommand(kind: .claude, in: p3)
    env.coordinator.applyPreviewState(registryError: .httpError(statusCode: 503))
    p3.dismissFromSubpalette()
    XCTAssertEqual(
      env.coordinator.registryError, .httpError(statusCode: 503),
      "3 段目滞在中に着地した未確認 registryError は消費せず保持")

    let p4 = makeReopenedPalette(env: env)
    try enterCustomCommand(kind: .claude, in: p4)
    env.coordinator.applyPreviewState(registryError: .networkError("new-recheck-fail"))
    p4.dismissFromSubpalette()
    XCTAssertEqual(
      env.coordinator.registryError, .networkError("new-recheck-fail"),
      "閲覧済みと異なる新 registryError は保護する")
  }

  func testCachedRegistryRecheckFailureMarksCaptionAndBreakdown() throws {
    let env = try makeEnv()
    defer { env.configStore.close() }
    let snap = makeSnapshot(claudeVer: "1.0.0")
    let status = HarnessAdapterStatus(
      kind: .claude, customCommand: nil, managedState: .notInstalled, detectedPath: nil,
      nodeToolchain: .init(node: nil, npm: nil),
      resolution: .failed(.adapterNotInstalled(.claude)), updateState: nil)

    for lang: Language in [.ja, .en] {
      let l10n = LocalizationStore(language: lang)
      let marker = l10n.string(.harnessAdapterRegCachedRecheckFail)

      env.coordinator.applyPreviewState(registrySnapshot: snap, registryError: .networkError("err"))
      let failSummary = HarnessAdapterPresentation.registrySummary(
        kind: .claude, status: status, coordinator: env.coordinator, l10n: l10n)
      let failDetail = HarnessAdapterRows.buildDetail(
        .init(
          kind: .claude, status: status, globalSettings: SettingsLayer(),
          workspaceOverrides: SettingsLayer(), coordinator: env.coordinator,
          copiedGuideText: nil, l10n: l10n))
      let failRegRow = try XCTUnwrap(
        failDetail.info.breakdownItems.first {
          $0.label == l10n.string(.harnessAdapterRowRegistry)
        })
      XCTAssertTrue(failSummary.contains("1.0.0") && failSummary.contains(marker), "\(failSummary)")
      XCTAssertTrue(
        failRegRow.value.contains("1.0.0") && failRegRow.value.contains(marker),
        "\(failRegRow.value)")

      env.coordinator.applyPreviewState(registrySnapshot: snap, registryError: nil)
      let okSummary = HarnessAdapterPresentation.registrySummary(
        kind: .claude, status: status, coordinator: env.coordinator, l10n: l10n)
      let okDetail = HarnessAdapterRows.buildDetail(
        .init(
          kind: .claude, status: status, globalSettings: SettingsLayer(),
          workspaceOverrides: SettingsLayer(), coordinator: env.coordinator,
          copiedGuideText: nil, l10n: l10n))
      let okRegRow = try XCTUnwrap(
        okDetail.info.breakdownItems.first {
          $0.label == l10n.string(.harnessAdapterRowRegistry)
        })
      XCTAssertFalse(okSummary.contains(marker))
      XCTAssertFalse(okRegRow.value.contains(marker))
    }
  }

  func testMutationUnavailableDisablesMutationRowsAndKeepsReadOnlyAndCustomCommand() throws {
    var copiedText: String?
    let env = try makeEnv(canMutateAdapters: { false }, copyToClipboard: { copiedText = $0 })
    defer { env.configStore.close() }
    _ = try Support.seedManagedBinary(
      in: env.adaptersDir, seed: .init(kind: .claude, version: "1.0.0"))
    env.coordinator.applyPreviewState(registrySnapshot: makeSnapshot(claudeVer: "2.0.0"))

    env.palette.openHarnessAdapters(focusing: nil)
    let ctrl = try XCTUnwrap(env.palette.activeSubpalette as? HarnessAdaptersSubpaletteController)
    assertNoDisabledCustomContent(in: env.palette.render.rows)
    XCTAssertEqual(ctrl.listRows.first, .mutationUnavailable)
    XCTAssertTrue(env.palette.render.rows[0].failure)
    XCTAssertFalse(env.palette.render.rows[0].enabled)
    let regCheckIdx = try XCTUnwrap(ctrl.listRows.firstIndex(of: .registryCheck))
    XCTAssertTrue(env.palette.render.rows[regCheckIdx].enabled)

    env.palette.openHarnessAdapters(focusing: .claude)
    assertNoDisabledCustomContent(in: env.palette.render.rows)
    XCTAssertEqual(ctrl.detailRows.first, .errorBanner)
    XCTAssertTrue(env.palette.render.rows[0].failure)
    let updateIdx = try XCTUnwrap(ctrl.detailRows.firstIndex(of: .update))
    let uninstallIdx = try XCTUnwrap(ctrl.detailRows.firstIndex(of: .uninstall))
    let fetchIdx = try XCTUnwrap(ctrl.detailRows.firstIndex(of: .fetchRegistry))
    let editIdx = try XCTUnwrap(ctrl.detailRows.firstIndex(of: .editCustomCommand))
    XCTAssertFalse(env.palette.render.rows[updateIdx].enabled, "更新行は非活性")
    XCTAssertFalse(env.palette.render.rows[uninstallIdx].enabled, "削除行は非活性")
    XCTAssertTrue(env.palette.render.rows[fetchIdx].enabled, "公式 Registry 再確認は有効")
    XCTAssertTrue(env.palette.render.rows[editIdx].enabled, "カスタムコマンド編集は有効")
    env.palette.render.selected = updateIdx
    env.palette.render.onActivate()
    XCTAssertFalse(env.coordinator.hasActiveOperations, "非活性の更新行を押下しても操作が始まらない")
    env.palette.render.selected = editIdx
    env.palette.render.onActivate()
    XCTAssertEqual(ctrl.page, .customCommand(.claude), "カスタムコマンド編集面へ遷移できる")
    env.palette.render.onLeft()

    env.palette.openHarnessAdapters(focusing: .codex)
    assertNoDisabledCustomContent(in: env.palette.render.rows)
    let installIdx = try XCTUnwrap(ctrl.detailRows.firstIndex(of: .install))
    XCTAssertFalse(env.palette.render.rows[installIdx].enabled, "導入行は非活性")
    let copyIdx = try XCTUnwrap(
      ctrl.detailRows.firstIndex {
        if case .copyManualGuide = $0 { true } else { false }
      })
    XCTAssertTrue(env.palette.render.rows[copyIdx].enabled, "手動導入コピー行は有効")
    env.palette.render.selected = copyIdx
    env.palette.render.onActivate()
    XCTAssertNotNil(copiedText, "読み取り専用の手動導入コピーが実行できる")
  }

  func testWillLeaveIsIdempotentAndProtectsSubsequentResults() throws {
    let env = try makeEnv()
    defer { env.configStore.close() }
    let v1 = HarnessSemVer(major: 1, minor: 0, patch: 0)

    env.coordinator.applyPreviewState(
      registryError: .networkError("seen-before-leave"),
      errorByKind: [.claude: .httpError(statusCode: 500)],
      noticeByKind: [.claude: .installed(v1, autoRetried: false)])
    env.palette.openHarnessAdapters(focusing: .claude)
    let ctrl = try XCTUnwrap(
      env.palette.activeSubpalette as? HarnessAdaptersSubpaletteController)

    env.palette.settleSubpalette()
    XCTAssertNil(env.palette.activeSubpalette, "settleSubpalette で activeSubpalette を解放する")
    XCTAssertNil(env.coordinator.errorByKind[.claude])
    XCTAssertNil(env.coordinator.noticeByKind[.claude])
    XCTAssertNil(env.coordinator.registryError)

    env.coordinator.applyPreviewState(
      registryError: .networkError("arrived-after-leave"),
      errorByKind: [.claude: .httpError(statusCode: 503)],
      noticeByKind: [.claude: .updated(v1, autoRetried: false)])
    ctrl.willLeave()
    env.palette.settleSubpalette()

    XCTAssertEqual(env.coordinator.errorByKind[.claude], .httpError(statusCode: 503))
    XCTAssertEqual(env.coordinator.noticeByKind[.claude], .updated(v1, autoRetried: false))
    XCTAssertEqual(env.coordinator.registryError, .networkError("arrived-after-leave"))
  }

  func testDetailAsyncAppendAndModeLeaveClearStaleBottomScrollEdge() throws {
    let env = try makeEnv()
    defer { env.configStore.close() }
    let palette = env.palette

    palette.openHarnessAdapters(focusing: .codex)
    let ctrl = try XCTUnwrap(palette.activeSubpalette as? HarnessAdaptersSubpaletteController)
    palette.render.jump(1)
    let beforeIdx = palette.render.selected
    let beforeRow = ctrl.detailRows[beforeIdx]
    XCTAssertEqual(palette.render.scrollEdgeRequest?.edge, .bottom)

    env.coordinator.applyPreviewState(registrySnapshot: makeSnapshot())
    XCTAssertEqual(ctrl.detailRows[palette.render.selected], beforeRow)
    let lastIdx = try XCTUnwrap(palette.render.lastEnabledRowIndex)
    XCTAssertLessThan(palette.render.selected, lastIdx, "下にコピー行が追加され非末尾化")
    XCTAssertNil(palette.render.scrollEdgeRequest, "非末尾化で残留 .bottom をクリア")

    let selectedAfterRebuild = palette.render.selected
    palette.render.move(-1)
    XCTAssertLessThan(palette.render.selected, selectedAfterRebuild, "↑ が逆スクロールせず上移動")
    XCTAssertNil(palette.render.scrollEdgeRequest)

    palette.render.jump(1)
    XCTAssertEqual(palette.render.scrollEdgeRequest?.edge, .bottom)
    palette.setMode(.root)
    XCTAssertNil(palette.render.scrollEdgeRequest, "setMode で scrollEdgeRequest をクリア")
    palette.render.requestScrollEdge(.top)
    XCTAssertEqual(palette.render.scrollEdgeRequest?.edge, .top)
    palette.setMode(.agent)
    XCTAssertNil(palette.render.scrollEdgeRequest, "非サブパレット間 setMode でもクリア")

    palette.openHarnessAdapters(focusing: .codex)
    palette.render.jump(1)
    XCTAssertEqual(palette.render.scrollEdgeRequest?.edge, .bottom)
    palette.leaveActiveSubpalette()
    XCTAssertNil(palette.render.scrollEdgeRequest, "leaveActiveSubpalette でクリア")
  }

  private func enterCustomCommand(
    kind: HarnessAgentKind, in palette: SettingsPaletteModel
  ) throws {
    palette.openHarnessAdapters(focusing: kind)
    let ctrl = try XCTUnwrap(palette.activeSubpalette as? HarnessAdaptersSubpaletteController)
    palette.render.selected = try XCTUnwrap(ctrl.detailRows.firstIndex(of: .editCustomCommand))
    XCTAssertTrue(palette.render.onRight())
    XCTAssertEqual(ctrl.page, .customCommand(kind))
  }
}
