import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 設定パレットの 6 セクション構成・ハーネス行のルートスコープ非依存・委譲型サブパレット契約
/// （`openSubpalette` / `RootRowIdentity` 復元 / 内部遷移・閉鎖時の `willLeave` フラッシュ）を守る。
///
/// 壊れると何が起きるか: セクション見出しへ選択が止まりキー操作が空振りする、workspace スコープ切替で
/// ハーネス行に誤った継承表示や `⌫` 解除が効く、サブパレットからの復帰位置がずれる、または画面遷移時に
/// 編集中のローカル指示下書きがフラッシュされず消失する。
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

  /// 6 セクション構成・見出しスキップ移動（↑↓・⌘↑↓）・絞り込み見出し出し分け・ハーネス/アプリ行の
  /// ルートスコープ非依存（継承注記なし・⌫ 無効）を検証する。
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

    // ⌘↑ / ⌘↓・↑ / ↓ はセクション見出しを飛ばして有効行だけへ着地する。
    palette.render.onJumpTop()
    XCTAssertEqual(palette.render.selected, 0, "⌘↑ は先頭有効行（スコープ行）")
    palette.render.onDown()
    XCTAssertEqual(
      palette.render.selected, palette.rootRowIndex(for: .fontSize),
      "スコープ行から ↓ は外観見出しを飛ばしてフォントサイズ行へ着地")
    palette.render.onJumpBottom()
    XCTAssertTrue(palette.render.rows[palette.render.selected].enabled, "⌘↓ は末尾有効行")
    XCTAssertEqual(palette.render.selected, palette.rootRowIndex(for: .language))

    // workspace スコープでも下段 2 セクション（ハーネス・アプリ）は継承注記・淡色・⌫ の対象外。
    var applied: [SettingChange] = []
    palette.onApply = { change, _ in applied.append(change) }
    palette.render.selected = 0
    palette.render.onActivate()  // workspace スコープへ反転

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

    // 複数セクションに跨る絞り込みは一致行のあるセクションのみ直前に見出しを出し、先頭一致行へ着地する。
    palette.render.query = "の"
    palette.render.onQueryChange()
    let filteredHeaders = palette.render.rows.filter(\.sectionHeader)
    XCTAssertGreaterThanOrEqual(filteredHeaders.count, 2, "一致した複数セクションの見出しのみ表示")
    XCTAssertTrue(palette.render.rows[0].sectionHeader)
    XCTAssertEqual(palette.render.selected, 1, "clampSelection で先頭有効行へ寄る")
    XCTAssertTrue(palette.render.rows[1].enabled)

    // クエリ消去で全行と index 0 スコープ行へ戻る。
    palette.render.query = ""
    palette.render.onQueryChange()
    XCTAssertEqual(palette.render.selected, 0, "クエリ消去後は index 0 スコープ行へ戻る")

    // 英語 UI ではルートセクション見出しが大文字で生成される。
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

  /// ハーネスセクションの 7 入口が仕様どおりの順序で連続配置される。
  func testHarnessSectionOrdersAllSevenEntries() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let palette = makePalette(harnessContext: try makeContext(store: store))

    let expectedIDs: [SettingsSubpaletteID] = [
      .harnessInstructions, .harnessSharedRules, .harnessRepositoryTrust, .harnessPlugins,
      .harnessStandalone, .harnessAdapters, .harnessPromptPreview,
    ]
    XCTAssertEqual(palette.harnessEntries.map(\.id), expectedIDs)
    let indices = try expectedIDs.map {
      try XCTUnwrap(palette.rootRowIndex(for: .subpalette($0)))
    }
    XCTAssertEqual(indices, Array(indices[0]..<(indices[0] + expectedIDs.count)))
    XCTAssertEqual(
      indices.map { palette.render.rows[$0].label },
      [
        "ローカル指示", "チーム共有ルール", "リポジトリの信頼", "プラグイン", "ローカル単発", "ACP アダプタ",
        "合成プレビュー",
      ])
  }

  /// 「リポジトリの信頼」「プラグイン」「ローカル単発」の補足は開封時の非同期集計の完了で root に反映され、
  /// 完了前は出さない。閉鎖時は進行中の集計を破棄する。
  func testExtensionSummaryArrivesAsynchronouslyAndCancelsOnDismiss() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let context = try makeContext(store: store)
    let orbe = URL(fileURLWithPath: try XCTUnwrap(context.repositoryTarget).worktreeRoot)
      .appendingPathComponent(".orbe", isDirectory: true)
    try ExtensionCatalogFixture.write(
      #"{"name":"lint"}"#, to: orbe.appendingPathComponent("plugins/lint/plugin.json"))
    try ExtensionCatalogFixture.roles(in: orbe, #"{"triage": {}}"#)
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

  /// `CLAUDE.md` / `AGENTS.md` の信頼の変更は拡張カタログに関係しないため、再集計しない。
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

  /// `openSubpalette(_:)` で直接遷移でき、絞り込み経由の潜りでも復帰時に `RootRowIdentity` で
  /// 該当ハーネス行へ選択復元する。未登録 ID は no-op。
  func testOpenSubpaletteAndRootRowIdentityRestoration() throws {
    let noHarness = makePalette()
    noHarness.openSubpalette(.harnessInstructions)
    XCTAssertEqual(noHarness.render.selected, noHarness.rootRowIndex(for: .fontSize))
    XCTAssertNil(noHarness.activeSubpalette, "入口が無いパレットでの openSubpalette は no-op")

    let store = HarnessConfigStore.open()
    defer { store.close() }
    let palette = makePalette(harnessContext: try makeContext(store: store))

    // 直接入口から合成プレビューを開き、← で戻ると合成プレビュー行へ復元する。
    palette.openSubpalette(.harnessPromptPreview)
    XCTAssertEqual(palette.activeSubpalette?.id, .harnessPromptPreview)
    palette.render.onLeft()
    XCTAssertNil(palette.activeSubpalette)
    XCTAssertEqual(
      palette.render.selected, palette.rootRowIndex(for: .subpalette(.harnessPromptPreview)))

    // 絞り込み中にチーム共有ルールへ潜って戻るとクエリが消えて該当行へ復元する。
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

  /// 内部モード遷移（戻る・別サブパレット切替・`drillIntoUpdate`）と scrim 閉鎖のすべてで
  /// `willLeave()` が発火し、ローカル指示の未フラッシュ下書きが DB へ同期保存される。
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

    // 1. openSubpalette で初期選択が適用され、別サブパレット切替時に旧コントローラの willLeave が走る。
    palette.openSubpalette(.harnessInstructions)
    let firstSpy = try XCTUnwrap(createdSpies.last)
    XCTAssertEqual(palette.render.selected, 1, "render が返した初期選択 index を適用")

    palette.openSubpalette(.harnessSharedRules)
    XCTAssertEqual(firstSpy.willLeaveCount, 1, "別サブパレットへの切替で旧 willLeave が走る")
    let secondSpy = try XCTUnwrap(createdSpies.last)

    // 2. drillIntoUpdate（setMode による別モード直遷移）でも willLeave が走る。
    palette.drillIntoUpdate()
    XCTAssertEqual(secondSpy.willLeaveCount, 1, "drillIntoUpdate でも willLeave が走る")
    XCTAssertNil(palette.activeSubpalette)

    // 3. scrim タップ閉鎖でも willLeave が走ってから onDismiss が呼ばれる。
    palette.openSubpalette(.harnessInstructions)
    let thirdSpy = try XCTUnwrap(createdSpies.last)
    palette.render.onScrimTap()
    XCTAssertEqual(thirdSpy.willLeaveCount, 1, "scrim タップ閉鎖で willLeave が走る")
    XCTAssertTrue(dismissed)

    // 4. 実ローカル指示コントローラでも drillIntoUpdate 直前にデバウンス中下書きが DB へ同期保存される。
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
