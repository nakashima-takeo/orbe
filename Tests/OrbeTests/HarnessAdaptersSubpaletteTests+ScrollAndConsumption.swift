import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 「ACP アダプタ」サブパレットの詳細面上端スクロール復帰、3 段目カスタムコマンド編集からの
/// 直接離脱時の閲覧済み結果消費・未確認結果保護、および `registryError` の消費・キャッシュ再確認失敗表示を守る。
///
/// 壊れると何が起きるか: 別 CLI 切替やエラー／完了バナー出現時にスクロールが下端残留してバナーが見切れる、
/// コピー押下や同一 CLI 再タップで勝手に先頭へ跳ね戻る、3 段目から直接閉じた際に過去結果が復活したり
/// 滞在中に新規着地した未確認結果まで消える、または再確認失敗時にキャッシュ表示と矛盾する。
extension HarnessAdaptersSubpaletteTests {
  /// CLI 詳細面の別 CLI 遷移および先頭バナー出現・変化時に `scrollEdgeRequest?.edge == .top` となり、
  /// 手動コピー行押下・同一 CLI 再タップ・同一 CLI 再 `focus`・無関係更新では上端スクロールを発行しないことを守る。
  func testDetailScrollToTopOnTabSwitchAndBannerChangePreservesPositionOnCopyAndRetap() throws {
    let env = try makeEnv()
    defer { env.configStore.close() }
    let palette = env.palette
    let snap = makeSnapshot()
    env.coordinator.applyPreviewState(registrySnapshot: snap)

    // 1. 一覧 → .claude 詳細遷移、および別 CLI (.codex) タブ切替で上端復帰。
    palette.openHarnessAdapters(focusing: .claude)
    let ctrl = try XCTUnwrap(palette.activeSubpalette as? HarnessAdaptersSubpaletteController)
    XCTAssertEqual(palette.render.scrollEdgeRequest?.edge, .top, "詳細初回遷移で上端復帰")

    palette.render.jump(1)
    XCTAssertEqual(palette.render.scrollEdgeRequest?.edge, .bottom)
    XCTAssertTrue(palette.render.onTab())
    XCTAssertEqual(ctrl.page, .detail(.codex))
    XCTAssertEqual(palette.render.scrollEdgeRequest?.edge, .top, "別 CLI 切替で上端復帰")

    // 2. 手動コピー行押下・同一 CLI セグメント再タップ・同一 CLI 再 focus では上端スクロールを発行しない。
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

    // 3. 別 CLI 直接 focus・先頭バナー出現・変化で上端復帰、同一バナー無変化は維持。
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

  /// 3 段目 `.customCommand(kind)` 滞在中に `willLeave()` または `focus(kind:)` で別面離脱したとき、
  /// 入場前に 2 段目で閲覧済みだった `(notice, error)` のみ消費され、滞在中に裏で新規着地した
  /// 未確認結果は保護されることを守る。
  func testCustomCommandDirectLeaveConsumesViewedResultOnlyAndProtectsUnviewed() throws {
    let env = try makeEnv()
    defer { env.configStore.close() }
    let v1 = HarnessSemVer(major: 1, minor: 0, patch: 0)

    // 1. 2 段目で閲覧済みだった (notice, error) は 3 段目からの willLeave() で両方消費される。
    env.coordinator.applyPreviewState(
      errorByKind: [.claude: .httpError(statusCode: 500)],
      noticeByKind: [.claude: .installed(v1, autoRetried: false)])
    let p1 = makeReopenedPalette(env: env)
    try enterCustomCommand(kind: .claude, in: p1)
    p1.dismissFromSubpalette()
    XCTAssertNil(env.coordinator.errorByKind[.claude], "3 段目 willLeave で閲覧済みエラーを消費")
    XCTAssertNil(env.coordinator.noticeByKind[.claude], "3 段目 willLeave で閲覧済み通知を消費")

    // 2. 3 段目からの focus(kind:) 別 CLI 直接遷移でも閲覧済み (notice, error) を消費する。
    env.coordinator.applyPreviewState(
      errorByKind: [.claude: .httpError(statusCode: 502)],
      noticeByKind: [.claude: .uninstalled(autoRetried: false)])
    let p2 = makeReopenedPalette(env: env)
    try enterCustomCommand(kind: .claude, in: p2)
    p2.openHarnessAdapters(focusing: .codex)
    XCTAssertNil(env.coordinator.errorByKind[.claude], "3 段目からの別 CLI 直接遷移で閲覧済みエラーを消費")
    XCTAssertNil(env.coordinator.noticeByKind[.claude], "3 段目からの別 CLI 直接遷移で閲覧済み通知を消費")
    p2.dismissFromSubpalette()

    // 3. 3 段目入場時は結果ゼロ → 滞在中に裏で新規着地した未確認結果は willLeave() で保護。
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

    // 4. 片方だけ新規結果へ差し替わった場合: 一致する閲覧済み notice のみ消費し、新規 error は保護する。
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

  /// 一覧・詳細で表示済みの `registryError` が `willLeave()` で消費される一方、
  /// 3 段目滞在中に着地した未確認 `registryError` は保護されることを守る。
  func testRegistryErrorConsumedAfterViewingAndProtectedWhenUnviewedInCustomCommand() throws {
    let env = try makeEnv()
    defer { env.configStore.close() }

    // 1. 一覧で表示済みの registryError は詳細遷移では保持され、willLeave() で消費される。
    env.coordinator.applyPreviewState(registryError: .networkError("offline-list"))
    let p1 = makeReopenedPalette(env: env)
    p1.openHarnessAdapters(focusing: nil)
    let ctrl1 = try XCTUnwrap(p1.activeSubpalette as? HarnessAdaptersSubpaletteController)
    XCTAssertTrue(ctrl1.listRows.contains(.registryError))
    p1.openHarnessAdapters(focusing: .claude)
    XCTAssertEqual(env.coordinator.registryError, .networkError("offline-list"))
    p1.dismissFromSubpalette()
    XCTAssertNil(env.coordinator.registryError, "一覧・詳細で表示済みの registryError を willLeave で消費")

    // 2. 詳細面のみ開いて表示した registryError も willLeave() で消費される。
    env.coordinator.applyPreviewState(registryError: .httpError(statusCode: 502))
    let p2 = makeReopenedPalette(env: env)
    p2.openHarnessAdapters(focusing: .claude)
    p2.dismissFromSubpalette()
    XCTAssertNil(env.coordinator.registryError, "詳細で表示済みの registryError を willLeave で消費")

    // 3. 3 段目滞在中に新規着地した未確認 registryError は willLeave() で保護される。
    let p3 = makeReopenedPalette(env: env)
    try enterCustomCommand(kind: .claude, in: p3)
    env.coordinator.applyPreviewState(registryError: .httpError(statusCode: 503))
    p3.dismissFromSubpalette()
    XCTAssertEqual(
      env.coordinator.registryError, .httpError(statusCode: 503),
      "3 段目滞在中に着地した未確認 registryError は消費せず保持")

    // 4. 2 段目で旧エラー閲覧後に 3 段目で別エラーが着地した場合も新エラーを保護する。
    let p4 = makeReopenedPalette(env: env)
    try enterCustomCommand(kind: .claude, in: p4)
    env.coordinator.applyPreviewState(registryError: .networkError("new-recheck-fail"))
    p4.dismissFromSubpalette()
    XCTAssertEqual(
      env.coordinator.registryError, .networkError("new-recheck-fail"),
      "閲覧済みと異なる新 registryError は保護する")
  }

  /// キャッシュ済み `registrySnapshot` 保持中の再確認失敗時（`registrySnapshot != nil && registryError != nil`）に、
  /// キャプション（`registrySummary`）と内訳（`registryBreakdownText`）へ `.harnessAdapterRegCachedRecheckFail` を表示する。
  func testCachedRegistryRecheckFailureMarksCaptionAndBreakdown() throws {
    let env = try makeEnv()
    defer { env.configStore.close() }
    let snap = makeSnapshot(claudeVer: "1.0.0")
    let status = HarnessAdapterStatus(
      kind: .claude, customCommand: nil, managedState: .notInstalled, detectedPath: nil,
      nodeToolchain: .init(node: nil, npm: nil), activeSource: nil, updateState: nil,
      resolutionError: .adapterNotInstalled(.claude))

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

      // 対の検証: 再確認成功時（registryError == nil）は再確認失敗表記を出さない。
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

  /// `canMutateAdapters == false` のときは一覧面・詳細面へ理由バナーを表示し、
  /// 導入・更新・再導入・削除行を非活性（`enabled == false`, `customContent == nil`）にしつつ、
  /// 読み取り専用の公式 Registry 確認・カスタムコマンド編集は維持する。
  func testMutationUnavailableDisablesMutationRowsAndKeepsReadOnlyAndCustomCommand() throws {
    var copiedText: String?
    let env = try makeEnv(canMutateAdapters: { false }, copyToClipboard: { copiedText = $0 })
    defer { env.configStore.close() }
    _ = try Support.seedManagedBinary(
      in: env.adaptersDir, seed: .init(kind: .claude, version: "1.0.0"))
    env.coordinator.applyPreviewState(registrySnapshot: makeSnapshot(claudeVer: "2.0.0"))

    // 1. 一覧面: 先頭に理由バナーが出て、CLI 詳細遷移と Registry 確認行は有効のまま。
    env.palette.openHarnessAdapters(focusing: nil)
    let ctrl = try XCTUnwrap(env.palette.activeSubpalette as? HarnessAdaptersSubpaletteController)
    assertNoDisabledCustomContent(in: env.palette.render.rows)
    XCTAssertEqual(ctrl.listRows.first, .mutationUnavailable)
    XCTAssertTrue(env.palette.render.rows[0].failure)
    XCTAssertFalse(env.palette.render.rows[0].enabled)
    let regCheckIdx = try XCTUnwrap(ctrl.listRows.firstIndex(of: .registryCheck))
    XCTAssertTrue(env.palette.render.rows[regCheckIdx].enabled)

    // 2. 詳細面（更新可能＋削除可能状態）: 理由バナーが出、update/uninstall は非活性で押下しても起動せず、
    //    再確認・カスタム編集は有効で実動作する。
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

    // 3. 詳細面（未導入状態）: install 行は非活性だが手動導入コピー行は有効でコピー実行できる。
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

  /// `willLeave()` および `settleSubpalette()` の 2 回目呼び出しは完全 no-op であり、
  /// 1 回目離脱後に裏で着地した未確認結果や `registryError` を誤消去しないことを守る。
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

  /// 詳細面の下端滞在中に Registry 確認完了で行が増え非末尾化したとき `.bottom` がクリアされ、
  /// `↑` で逆スクロールせず上移動すること、および `setMode` / `leaveActiveSubpalette` で
  /// `scrollEdgeRequest` が残留しないことを守る。
  func testDetailAsyncAppendAndModeLeaveClearStaleBottomScrollEdge() throws {
    let env = try makeEnv()
    defer { env.configStore.close() }
    let palette = env.palette

    // 1. Registry 未取得で .codex 詳細を開き、末尾行から .bottom まで下端到達する。
    palette.openHarnessAdapters(focusing: .codex)
    let ctrl = try XCTUnwrap(palette.activeSubpalette as? HarnessAdaptersSubpaletteController)
    palette.render.jump(1)
    let beforeIdx = palette.render.selected
    let beforeRow = ctrl.detailRows[beforeIdx]
    XCTAssertEqual(palette.render.scrollEdgeRequest?.edge, .bottom)

    // 2. Registry 到着で末尾の下に手動コピー行が追加されると選択行は非末尾化し .bottom が消える。
    env.coordinator.applyPreviewState(registrySnapshot: makeSnapshot())
    XCTAssertEqual(ctrl.detailRows[palette.render.selected], beforeRow)
    let lastIdx = try XCTUnwrap(palette.render.lastEnabledRowIndex)
    XCTAssertLessThan(palette.render.selected, lastIdx, "下にコピー行が追加され非末尾化")
    XCTAssertNil(palette.render.scrollEdgeRequest, "非末尾化で残留 .bottom をクリア")

    let selectedAfterRebuild = palette.render.selected
    palette.render.move(-1)
    XCTAssertLessThan(palette.render.selected, selectedAfterRebuild, "↑ が逆スクロールせず上移動")
    XCTAssertNil(palette.render.scrollEdgeRequest)

    // 3. .bottom 滞在から直接別モード遷移・非サブパレット間 setMode・サブパレット離脱で残留しない。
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
