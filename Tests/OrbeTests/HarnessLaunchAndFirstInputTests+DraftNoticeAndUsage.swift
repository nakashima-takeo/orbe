import AppKit
import Foundation
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// 0 ターン目ドラフトの異常時 1 行案内（`HarnessDraftAdapterNoticeView`）の正常時ゼロサイズ・異常時遷移と、
/// ドラフト用モデルポップオーバー確定時の stale 使用量更新および手動選択履歴の保持を守る。
///
/// 壊れると何が起きるか。正常なドラフト画面のフッター帯下に空余白が残りポップオーバーと干渉する。
/// 未導入・設定エラーの案内や設定リンクが出ない。別 CLI へ切り替えてもフッター帯の使用量が古いまま残る。
extension HarnessLaunchAndFirstInputTests {
  /// `HarnessDraftAdapterNoticeView` は正常時に高さ・余白とも消費せず、異常時（選択中 CLI の未導入・設定エラー、
  /// または全 CLI 未導入）のみ 1 行案内と「ACP アダプタを設定」操作を表示する。
  func testDraftAdapterNoticeConsumesZeroSpaceWhenHealthyAndRendersActionOnError() throws {
    enableSwiftUIAccessibility()
    var openedTargets: [HarnessAgentKind?] = []
    let actions = HarnessStreamActions(onOpenAdapterSettings: { openedTargets.append($0) })
    let configureTitle = L10n.string(.harnessActionConfigureAdapter, .ja)

    let healthy = DesignSceneFixtures.harnessDraftPresentation(
      kind: .claude, available: Set(HarnessAgentKind.allCases))
    XCTAssertEqual(draftNoticeSize(healthy, actions: actions), .zero, "正常時は高さも余白も消費しない")
    let healthyWindow = mountDraftNotice(healthy, actions: actions)
    XCTAssertTrue(try accessibilityStaticTexts(in: healthyWindow).isEmpty)
    XCTAssertNil(findButton(titled: configureTitle, in: try accessibilityNodes(in: healthyWindow)))
    healthyWindow.contentView = nil

    let configError = HarnessAdapterError.invalidCustomCommand(.claude, "bad-cmd")
    let configErrorPresentation = HarnessDraftPresentation(
      draft: HarnessDraftConfig(kind: .claude, model: nil),
      environment: HarnessDraftEnvironment(adapterStatuses: [
        .claude: HarnessAdapterStatus(
          kind: .claude, customCommand: "bad-cmd", managedState: .notInstalled, detectedPath: nil,
          nodeToolchain: HarnessNodeToolchain(node: nil, npm: nil),
          resolution: .failed(configError), updateState: nil),
        .codex: DesignSceneFixtures.harnessAdapterStatus(.codex, available: true),
        .agy: DesignSceneFixtures.harnessAdapterStatus(.agy, available: true),
      ]))

    for (presentation, expectedMessage) in [
      (
        DesignSceneFixtures.harnessDraftPresentation(kind: .codex, available: [.claude, .agy]),
        HarnessAdapterError.adapterNotInstalled(.codex).localizedMessage(.ja)
      ),
      (configErrorPresentation, configError.localizedMessage(.ja)),
      (
        DesignSceneFixtures.harnessDraftPresentation(kind: nil, available: []),
        HarnessAdapterError.noAdapterInstalled.localizedMessage(.ja)
      ),
    ] {
      try assertDraftNoticeRendersAndPresses(
        presentation, expectedMessage: expectedMessage, configureTitle: configureTitle,
        actions: actions)
    }

    XCTAssertEqual(openedTargets, [.codex, .claude, nil])
  }

  /// ドラフトのモデルポップオーバー確定時は、選択先 CLI の stale な使用量更新だけを同期起動し、
  /// `last_manual_selection` と他 CLI の `last_manual_cli_models` 記憶を保つ。
  func testDraftModelPopoverSelectionRefreshesOnlySelectedStaleUsageAndKeepsManualHistory() throws {
    let usageProvider = makeDraftUsageProvider()
    let wc = try makeAllInstalledDraftWindowController()
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    var uptime: TimeInterval = 1_000
    wc.harnessRuntime.usageStore.monotonicNow = { uptime }
    let (body, stream) = try launchDraft(in: wc)
    stream.actions.onSetDraftModel("claude-opus-4-7", .claude)

    // 開いたまま TTL を超過させた状態で codex のモデルを確定すると、codex だけ再取得が走る。
    openDraftModelPaletteAndWaitUsage(stream: stream, wc: wc)
    usageProvider.calls.set([])
    uptime += 1_000
    try XCTUnwrap(wc.model.harnessModelPalette).tap("codex/option/gpt-5.4")
    XCTAssertNil(wc.model.harnessModelPalette, "確定と同じターンでポップオーバーを閉じる")
    XCTAssertEqual(
      body.draftConfig,
      HarnessDraftConfig(kind: .codex, model: "gpt-5.4", selectionIsFixed: true))
    XCTAssertEqual(
      wc.harnessConfigStore.snapshot().lastManualSelection(),
      HarnessManualSelection(kind: .codex, model: "gpt-5.4"))
    XCTAssertEqual(
      wc.harnessConfigStore.snapshot().lastManualModel(for: .claude), "claude-opus-4-7",
      "別 CLI 確定でも前 CLI のモデル記憶を保つ")
    pumpMain(until: { usageProvider.calls.get().count == 1 }, "選択先 codex の stale 使用量更新が走る")
    pumpMain(
      until: { !wc.harnessRuntime.usageStore.quotasByKind.values.contains(where: \.isRefreshing) })
    XCTAssertEqual(usageProvider.calls.get().map(\.kind), [.codex], "選択先以外の stale CLI は取得しない")

    // TTL を再度超過させて未取得 agy の既定モデルを確定すると、agy だけ更新が走り codex の記憶を保つ。
    openDraftModelPaletteAndWaitUsage(stream: stream, wc: wc)
    usageProvider.calls.set([])
    uptime += 1_000
    try XCTUnwrap(wc.model.harnessModelPalette).tap("agy/default")
    XCTAssertEqual(
      body.draftConfig, HarnessDraftConfig(kind: .agy, model: nil, selectionIsFixed: true))
    XCTAssertEqual(
      wc.harnessConfigStore.snapshot().lastManualSelection(),
      HarnessManualSelection(kind: .agy, model: nil))
    XCTAssertEqual(wc.harnessConfigStore.snapshot().lastManualModel(for: .codex), "gpt-5.4")
    pumpMain(until: { usageProvider.calls.get().count == 1 }, "選択先 agy の stale 使用量更新が走る")
    XCTAssertEqual(usageProvider.calls.get().map(\.kind), [.agy])
  }

  // MARK: - Helpers

  private func makeDraftNoticeStream(
    _ presentation: HarnessDraftPresentation, actions: HarnessStreamActions
  ) -> HarnessStreamModel {
    HarnessStreamModel.preview(
      screenMode: .draft(banner: nil), cwd: repo.root,
      previewNow: DesignSceneFixtures.designOpenedAt,
      usageStore: DesignSceneFixtures.harnessPreviewUsageStore(),
      workingLocation: DesignSceneFixtures.harnessWorkingLocation(),
      fresh: .init(presentation: presentation),
      actions: actions)
  }

  private func draftNoticeSize(
    _ presentation: HarnessDraftPresentation, actions: HarnessStreamActions
  ) -> CGSize {
    let stream = makeDraftNoticeStream(presentation, actions: actions)
    let controller = NSHostingController(
      rootView: HarnessDraftAdapterNoticeView(model: stream)
        .environment(\.localization, LocalizationStore(language: .ja)))
    return controller.sizeThatFits(in: CGSize(width: 640, height: 120))
  }

  private func mountDraftNotice(
    _ presentation: HarnessDraftPresentation, actions: HarnessStreamActions
  ) -> OrbeWindowFake {
    let stream = makeDraftNoticeStream(presentation, actions: actions)
    let hosting = NSHostingView(
      rootView: HarnessDraftAdapterNoticeView(model: stream)
        .environment(\.localization, LocalizationStore(language: .ja)))
    let window = OrbeWindowFake()
    window.setFrame(NSRect(x: 0, y: 0, width: 640, height: 120), display: false)
    hosting.frame = NSRect(x: 0, y: 0, width: 640, height: 120)
    window.contentView = hosting
    flush(window)
    return window
  }

  private func assertDraftNoticeRendersAndPresses(
    _ presentation: HarnessDraftPresentation,
    expectedMessage: String,
    configureTitle: String,
    actions: HarnessStreamActions
  ) throws {
    XCTAssertGreaterThan(draftNoticeSize(presentation, actions: actions).height, 0)
    let window = mountDraftNotice(presentation, actions: actions)
    defer { window.contentView = nil }
    XCTAssertTrue(try accessibilityStaticTexts(in: window).contains(expectedMessage))
    let button = try XCTUnwrap(
      findButton(titled: configureTitle, in: try accessibilityNodes(in: window)))
    XCTAssertTrue(button.performPress())
  }

  private func makeDraftUsageProvider() -> StubHarnessUsageProvider {
    let provider = StubHarnessUsageProvider()
    let samplePool = HarnessQuotaPool(
      id: HarnessQuotaPool.codexBasePoolId, label: nil,
      fiveHour: HarnessQuotaWindow(usedFraction: 0.2, resetsAt: nil, status: nil), weekly: nil)
    provider.outcomes.set([
      .codex: .loaded(pools: [samplePool], overage: nil),
      .agy: .loaded(pools: [samplePool], overage: nil),
    ])
    HarnessUsageProviderFactory.makeOverride = { provider }
    return provider
  }

  private func makeAllInstalledDraftWindowController() throws -> WindowController {
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] = fakeACPCommand()
    global[SettingKeys.harnessAdapterCommandCodex] =
      "'\(HarnessTestSupport.fakeACPPath)' --cli-style codex"
    global[SettingKeys.harnessAdapterCommandAgy] =
      "'\(HarnessTestSupport.fakeACPPath)' --cli-style agy"
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])], global: global)
    _ = wc.harnessHubRegistry.commitModelCache(
      kind: .codex,
      choice: HarnessModelChoice(
        configId: "model", currentValue: "gpt-5.4",
        options: [HarnessACPSelectOption(value: "gpt-5.4", name: "gpt-5.4")]),
      origin: .acp)
    return wc
  }

  private func openDraftModelPaletteAndWaitUsage(
    stream: HarnessStreamModel, wc: WindowController
  ) {
    stream.openModelPalette()
    pumpMain(
      until: { !wc.harnessRuntime.usageStore.quotasByKind.values.contains(where: \.isRefreshing) },
      "開封時の使用量取得が完了する")
  }
}
