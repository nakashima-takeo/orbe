import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class SettingsPaletteHarnessRootTests: OrbeTestCase {
  private final class SpySubpaletteController: SettingsSubpaletteController {
    let id: SettingsSubpaletteID
    private let host: SettingsSubpaletteHost
    var renderCount = 0
    var willLeaveCount = 0
    var escapeConsumed = false
    var initialSelection: Int?

    init(id: SettingsSubpaletteID, host: SettingsSubpaletteHost) {
      self.id = id
      self.host = host
    }

    func render(into palette: PaletteModel) -> Int? {
      renderCount += 1
      palette.fieldVisible = false
      palette.breadcrumb = "‹ \(id)"
      palette.rows = [
        PaletteModel.RowItem(label: "row-0"),
        PaletteModel.RowItem(label: "row-1"),
      ]
      return initialSelection
    }

    func handleLeft() { host.returnToRoot() }
    func handleEscape() -> Bool { escapeConsumed }
    func willLeave() { willLeaveCount += 1 }
  }

  private func makeContext(store: HarnessConfigStore) throws -> HarnessSettingsContext {
    let repoDir = TestScratch.caseDir.appendingPathComponent(
      "root-repo-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(
      at: repoDir.appendingPathComponent(".git", isDirectory: true),
      withIntermediateDirectories: true)
    let target = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: repoDir.path))
    return HarnessSettingsContext(
      configStore: store,
      workspaceId: UUID(),
      workspaceName: "main",
      repositoryTarget: target,
      userRoot: TestScratch.caseDir,
      scheduleDebounce: { _, _ in {} },
      copyToClipboard: { _ in }
    )
  }

  private func makePalette(
    harnessContext: HarnessSettingsContext? = nil,
    harnessEntries: [SettingsSubpaletteEntry]? = nil,
    update: UpdateState? = nil
  ) -> SettingsPaletteModel {
    var global = SettingsLayer()
    global[SettingKeys.fontSize] = 13
    return SettingsPaletteModel(
      values: ScopedSettingsValues(scope: .global, global: global),
      fontNames: ["Menlo"],
      agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: .ja),
      update: update,
      harnessContext: harnessContext,
      harnessEntries: harnessEntries
    )
  }

  func testRootSectionsNavigationFilteringAndScopeIndependence() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let palette = makePalette(harnessContext: try makeContext(store: store))

    let headerIndices = palette.render.rows.enumerated().compactMap {
      $0.element.sectionHeader ? $0.offset : nil
    }
    XCTAssertEqual(headerIndices.count, 6, "ハーネス含む全 6 セクション見出しが並ぶ")
    for idx in headerIndices {
      XCTAssertFalse(palette.render.rows[idx].enabled, "セクション見出しは選択不可")
    }

    palette.render.onJumpTop()
    XCTAssertEqual(palette.render.selected, 0, "⌘↑ は先頭有効行（スコープ行）")
    palette.render.onDown()
    XCTAssertEqual(
      palette.render.selected, palette.rootRowIndex(for: .fontSize),
      "スコープ行から ↓ は外観見出しを飛ばしてフォントサイズ行へ着地")
    palette.render.onJumpBottom()
    XCTAssertTrue(palette.render.rows[palette.render.selected].enabled, "⌘↓ は末尾有効行")
    XCTAssertEqual(palette.render.selected, palette.rootRowIndex(for: .language))

    var applied: [SettingChange] = []
    palette.onApply = { change, _ in applied.append(change) }
    palette.render.selected = 0
    palette.render.onActivate()

    let fontIdx = try XCTUnwrap(palette.rootRowIndex(for: .fontSize))
    let instIdx = try XCTUnwrap(palette.rootRowIndex(for: .subpalette(.harnessInstructions)))
    let langIdx = try XCTUnwrap(palette.rootRowIndex(for: .language))
    XCTAssertTrue(palette.render.rows[fontIdx].inherited, "上段設定行は workspace スコープで継承表示")
    XCTAssertFalse(palette.render.rows[instIdx].inherited, "ハーネス行はルートスコープ非依存")
    XCTAssertNil(palette.render.rows[instIdx].detail)
    XCTAssertFalse(palette.render.rows[langIdx].inherited, "アプリ行はルートスコープ非依存")

    palette.render.selected = instIdx
    palette.render.onDelete()
    XCTAssertTrue(applied.isEmpty, "ハーネス行で ⌫ を押しても設定解除が起きない")

    palette.render.query = "の"
    palette.render.onQueryChange()
    let filteredHeaders = palette.render.rows.filter(\.sectionHeader)
    XCTAssertGreaterThanOrEqual(filteredHeaders.count, 2, "一致した複数セクションの見出しのみ表示")
    XCTAssertTrue(palette.render.rows[0].sectionHeader)
    XCTAssertEqual(palette.render.selected, 1, "clampSelection で先頭有効行へ寄る")
    XCTAssertTrue(palette.render.rows[1].enabled)

    palette.render.query = ""
    palette.render.onQueryChange()
    XCTAssertEqual(palette.render.selected, 0, "クエリ消去後は index 0 スコープ行へ戻る")

    let enPalette = SettingsPaletteModel(
      values: ScopedSettingsValues(scope: .global, global: SettingsLayer()),
      fontNames: ["Menlo"], agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: .en),
      harnessContext: try makeContext(store: store))
    let enHeaders = enPalette.render.rows.filter(\.sectionHeader).map(\.label)
    XCTAssertEqual(
      enHeaders, ["APPEARANCE", "AGENTS", "NOTIFICATIONS", "WORKFLOW", "HARNESS", "APP"],
      "ルートセクション見出しは生成時に大文字化される")
  }

  func testHarnessSectionOrdersAllEightEntries() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let palette = makePalette(harnessContext: try makeContext(store: store))

    let expectedIDs: [SettingsSubpaletteID] = [
      .harnessInstructions, .harnessSharedRules, .harnessRepositoryTrust, .harnessPlugins,
      .harnessStandalone, .harnessFallback, .harnessAdapters, .harnessPromptPreview,
    ]
    XCTAssertEqual(palette.harnessEntries.map(\.id), expectedIDs)
    let indices = try expectedIDs.map {
      try XCTUnwrap(palette.rootRowIndex(for: .subpalette($0)))
    }
    XCTAssertEqual(indices, Array(indices[0]..<(indices[0] + expectedIDs.count)))
    XCTAssertEqual(
      indices.map { palette.render.rows[$0].label },
      [
        "ローカル指示", "チーム共有ルール", "リポジトリの信頼", "プラグイン", "ローカル単発",
        "ハーネスのフォールバック", "ACP アダプタ", "合成プレビュー",
      ])
  }

  func testExtensionSummaryArrivesAsynchronouslyAndCancelsOnDismiss() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let context = try makeContext(store: store)
    let orbe = URL(fileURLWithPath: try XCTUnwrap(context.repositoryTarget).worktreeRoot)
      .appendingPathComponent(".orbe", isDirectory: true)
    try ExtensionCatalogFixture.write(
      #"{"name":"lint"}"#, to: orbe.appendingPathComponent("plugins/lint/plugin.json"))
    try ExtensionCatalogFixture.agent(in: orbe, "a/triage")
    try ExtensionCatalogFixture.agent(in: orbe, "b/triage")
    let palette = makePalette(harnessContext: context)
    let trustIndex = try XCTUnwrap(palette.rootRowIndex(for: .subpalette(.harnessRepositoryTrust)))
    let pluginsIndex = try XCTUnwrap(palette.rootRowIndex(for: .subpalette(.harnessPlugins)))
    let standaloneIndex = try XCTUnwrap(
      palette.rootRowIndex(for: .subpalette(.harnessStandalone)))
    XCTAssertNil(palette.render.rows[trustIndex].detail, "集計の完了前は補足を出さない")
    XCTAssertNil(palette.render.rows[standaloneIndex].detail)

    let session = try XCTUnwrap(palette.harnessSession?.extensionSummary)
    palette.startHarnessExtensionScan()
    XCTAssertTrue(session.isScanning, "初回集計はメインスレッド外で実行する")
    XCTAssertNil(palette.render.rows[trustIndex].detail, "集計の完了まで補足を出さない")
    XCTAssertTrue(waitUntil { palette.render.rows[trustIndex].detail != nil })
    XCTAssertEqual(palette.render.rows[trustIndex].detail, "未信頼 · プラグイン 1 · 単発 1")
    XCTAssertEqual(
      palette.render.rows[pluginsIndex].detail, "1 件 · 要確認", "未信頼のリポジトリ由来は要確認を併記する")
    XCTAssertEqual(palette.render.rows[standaloneIndex].detail, "1 件 · 要確認")

    try store.setRepositoryTrust(scope: try XCTUnwrap(context.repositoryTarget).scope)
    XCTAssertTrue(session.isScanning, "外部からの信頼付与で再集計を始める")
    palette.render.onScrimTap()
    XCTAssertFalse(session.isScanning, "閉鎖で進行中の集計を破棄する")
  }

  func testUntrustedRepositoryWithoutDefinitionsIsShownAsUntrusted() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let palette = makePalette(harnessContext: try makeContext(store: store))
    let session = try XCTUnwrap(palette.harnessSession?.extensionSummary)
    let index = try XCTUnwrap(palette.rootRowIndex(for: .subpalette(.harnessRepositoryTrust)))
    palette.startHarnessExtensionScan()
    XCTAssertTrue(waitUntil { !session.isScanning })
    XCTAssertEqual(palette.render.rows[index].detail, "未信頼")
  }

  func testSharedInstructionTrustChangeDoesNotRescanExtensions() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let context = try makeContext(store: store)
    let palette = makePalette(harnessContext: context)
    let session = try XCTUnwrap(palette.harnessSession?.extensionSummary)
    palette.startHarnessExtensionScan()
    XCTAssertTrue(waitUntil { !session.isScanning })

    try store.setSharedInstructionTrust(
      scope: try XCTUnwrap(context.repositoryTarget).scope, file: .claudeMd,
      digestSHA256: String(repeating: "a", count: 64))
    XCTAssertFalse(session.isScanning)
  }

  func testOpenSubpaletteAndRootRowIdentityRestoration() throws {
    let noHarness = makePalette()
    noHarness.openSubpalette(.harnessInstructions)
    XCTAssertEqual(noHarness.render.selected, noHarness.rootRowIndex(for: .fontSize))
    XCTAssertNil(noHarness.activeSubpalette, "入口が無いパレットでの openSubpalette は no-op")

    let store = HarnessConfigStore.open()
    defer { store.close() }
    let palette = makePalette(harnessContext: try makeContext(store: store))

    palette.openSubpalette(.harnessPromptPreview)
    XCTAssertEqual(palette.activeSubpalette?.id, .harnessPromptPreview)
    palette.render.onLeft()
    XCTAssertNil(palette.activeSubpalette)
    XCTAssertEqual(
      palette.render.selected, palette.rootRowIndex(for: .subpalette(.harnessPromptPreview)))

    palette.render.query = "チーム共有"
    palette.render.onQueryChange()
    XCTAssertEqual(palette.render.rows.count, 2, "ハーネス見出し＋チーム共有ルール")
    palette.render.onActivate()
    XCTAssertEqual(palette.activeSubpalette?.id, .harnessSharedRules)
    palette.render.onEscape()
    XCTAssertEqual(palette.render.query, "")
    XCTAssertEqual(
      palette.render.selected, palette.rootRowIndex(for: .subpalette(.harnessSharedRules)))
  }

  func testInternalModeTransitionsAndScrimDismissFlushActiveSubpalette() throws {
    var createdSpies: [SpySubpaletteController] = []
    let entries: [SettingsSubpaletteEntry] = [
      SettingsSubpaletteEntry(
        id: .harnessInstructions, labelKey: .settingsHarnessInstructionsLabel
      ) { host in
        let spy = SpySubpaletteController(id: .harnessInstructions, host: host)
        spy.initialSelection = 1
        createdSpies.append(spy)
        return spy
      },
      SettingsSubpaletteEntry(
        id: .harnessSharedRules, labelKey: .settingsHarnessSharedRulesLabel
      ) { host in
        let spy = SpySubpaletteController(id: .harnessSharedRules, host: host)
        createdSpies.append(spy)
        return spy
      },
    ]
    let palette = makePalette(harnessEntries: entries, update: UpdateState(currentVersion: "1.0.0"))
    var dismissed = false
    palette.onDismiss = { dismissed = true }

    palette.openSubpalette(.harnessInstructions)
    let firstSpy = try XCTUnwrap(createdSpies.last)
    XCTAssertEqual(palette.render.selected, 1, "render が返した初期選択 index を適用")

    palette.openSubpalette(.harnessSharedRules)
    XCTAssertEqual(firstSpy.willLeaveCount, 1, "別サブパレットへの切替で旧 willLeave が走る")
    let secondSpy = try XCTUnwrap(createdSpies.last)

    palette.drillIntoUpdate()
    XCTAssertEqual(secondSpy.willLeaveCount, 1, "drillIntoUpdate でも willLeave が走る")
    XCTAssertNil(palette.activeSubpalette)

    palette.openSubpalette(.harnessInstructions)
    let thirdSpy = try XCTUnwrap(createdSpies.last)
    palette.render.onScrimTap()
    XCTAssertEqual(thirdSpy.willLeaveCount, 1, "scrim タップ閉鎖で willLeave が走る")
    XCTAssertTrue(dismissed)

    let store = HarnessConfigStore.open()
    defer { store.close() }
    let ctx = try makeContext(store: store)
    let realPalette = makePalette(harnessContext: ctx, update: UpdateState(currentVersion: "1.0.0"))
    realPalette.openSubpalette(.harnessInstructions)
    let ctrl = try XCTUnwrap(
      realPalette.activeSubpalette as? HarnessInstructionsSubpaletteController)
    ctrl.editor.currentDraft = "遷移前フラッシュ確認"
    let commonDir = try XCTUnwrap(ctx.repositoryTarget?.gitCommonDir)
    XCTAssertNil(store.instruction(scope: .repository(commonDir)), "前提: デバウンス未発火で DB 未保存")

    realPalette.drillIntoUpdate()
    XCTAssertEqual(
      store.instruction(scope: .repository(commonDir)), "遷移前フラッシュ確認",
      "drillIntoUpdate 経由の内部遷移で未フラッシュ下書きが同期保存される")
  }
}
