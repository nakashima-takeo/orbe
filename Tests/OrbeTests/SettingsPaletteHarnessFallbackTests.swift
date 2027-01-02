import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class SettingsPaletteHarnessFallbackTests: OrbeTestCase {
  let workspaceId = UUID()
  let opus = HarnessFallbackCandidate(kind: .claude, model: "claude-opus-4-6")
  let gpt = HarnessFallbackCandidate(kind: .codex, model: "gpt-5.4")

  func makeContext(
    store: HarnessConfigStore,
    resolveModelOptions:
      @escaping (HarnessAgentKind) -> HarnessModelCatalogResolvedOptions = { _ in .empty },
    modelProbeStore: HarnessModelProbeStore? = nil
  ) -> HarnessSettingsContext {
    HarnessSettingsContext(
      configStore: store,
      workspaceId: workspaceId,
      workspaceName: "orbe-ws",
      repositoryTarget: nil,
      userRoot: TestScratch.caseDir.appendingPathComponent("fallback-user", isDirectory: true),
      scheduleDebounce: { _, _ in {} },
      copyToClipboard: { _ in },
      resolveModelOptions: resolveModelOptions, modelProbeStore: modelProbeStore)
  }

  func makePalette(
    context: HarnessSettingsContext, scope: SettingsScope = .global
  ) -> SettingsPaletteModel {
    SettingsPaletteModel(
      values: ScopedSettingsValues(scope: scope),
      fontNames: ["Menlo"],
      agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: .ja),
      harnessContext: context,
      workspaceId: workspaceId)
  }

  func open(
    context: HarnessSettingsContext, scope: SettingsScope = .global
  ) -> SettingsPaletteModel {
    let palette = makePalette(context: context, scope: scope)
    palette.openSubpalette(.harnessFallback)
    return palette
  }

  func row(
    _ label: String, in palette: SettingsPaletteModel,
    file: StaticString = #filePath, line: UInt = #line
  ) throws -> Int {
    try XCTUnwrap(
      palette.render.rows.firstIndex { $0.label == label }, "行「\(label)」が見つからない",
      file: file, line: line)
  }

  func hasRow(_ label: String, in palette: SettingsPaletteModel) -> Bool {
    palette.render.rows.contains { $0.label == label }
  }

  func addCandidate(_ query: String, in palette: SettingsPaletteModel) throws {
    palette.render.selected = try row("候補を追加", in: palette)
    palette.render.onActivate()
    palette.render.query = query
    palette.render.onQueryChange()
    palette.render.onActivate()
  }

  func testPriorityEditsSaveImmediatelyAndSelectionFollows() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let palette = open(context: makeContext(store: store))
    let global = { store.snapshot().fallback.globalChain }

    try addCandidate("claude claude-opus-4-6", in: palette)
    try addCandidate("codex gpt-5.4", in: palette)
    XCTAssertEqual(global(), [opus, gpt])
    XCTAssertEqual(palette.render.rows[palette.render.selected].label, "gpt-5.4 (codex)")

    XCTAssertEqual(palette.render.onOptionUp?(), true)
    XCTAssertEqual(global(), [gpt, opus])
    XCTAssertEqual(
      palette.render.rows[palette.render.selected].label, "gpt-5.4 (codex)", "選択が移動先へ追従する")
    _ = palette.render.onOptionUp?()
    XCTAssertEqual(global(), [gpt, opus], "先頭より上へは動かない")

    palette.render.selected = try row("claude-opus-4-6 (claude)", in: palette)
    palette.render.onDelete()
    XCTAssertEqual(global(), [gpt])
  }

  func testConditionRowsWriteAppWideValuesRegardlessOfRootScope() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let palette = open(context: makeContext(store: store), scope: .workspace)
    var applied: [(SettingChange, SettingsScope)] = []
    palette.onApply = { applied.append(($0, $1)) }
    XCTAssertEqual(palette.render.headerPills.map(\.label), ["アプリ全体"])
    XCTAssertFalse(palette.render.onTab(), "スコープを切り替えない")

    palette.render.selected = try row("退避しきい値  100%（上限のみ）", in: palette)
    palette.render.onActivate()
    XCTAssertTrue(palette.render.onRight())
    XCTAssertEqual(palette.values.effHarnessFallbackThreshold, .percent90, "100% → 95% → 90% と循環する")
    XCTAssertEqual(palette.render.rows[palette.render.selected].label, "退避しきい値  90%")

    palette.render.selected = try row("従量課金枠  使わない", in: palette)
    palette.render.onActivate()
    XCTAssertEqual(palette.values.effHarnessFallbackOverage, .afterPlan)
    XCTAssertEqual(applied.map(\.1), [.global, .global, .global])

    palette.render.selected = try row("退避しきい値  90%", in: palette)
    palette.render.onDelete()
    XCTAssertEqual(applied.count, 3, "⌫ は優先順の候補だけに効く")
    XCTAssertFalse(palette.values.isOverriddenByWorkspace(.harnessFallbackThreshold))
  }

  func testUnavailableDatabaseClosesOnlyPrioritySection() throws {
    let store = HarnessConfigStore.open()
    store.close()
    let palette = open(context: makeContext(store: store))
    var applied: [SettingChange] = []
    palette.onApply = { change, _ in applied.append(change) }

    XCTAssertTrue(palette.render.rows.contains { $0.failure }, "優先順の位置に失敗理由の行を出す")
    XCTAssertFalse(hasRow("候補を追加", in: palette))
    palette.render.selected = try row("退避しきい値  100%（上限のみ）", in: palette)
    palette.render.onActivate()
    XCTAssertEqual(palette.values.effHarnessFallbackThreshold, .percent95)
    XCTAssertEqual(applied.count, 1, "切替条件は設定 DB によらず書ける")
  }

  func testRootRowSummarizesPriorityWithoutScopeNotes() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    try store.setGlobalFallbackPriority([gpt, opus])
    for scope in [SettingsScope.global, .workspace] {
      let palette = makePalette(context: makeContext(store: store), scope: scope)
      let index = try XCTUnwrap(palette.rootRowIndex(for: .subpalette(.harnessFallback)))
      let row = palette.render.rows[index]
      XCTAssertEqual(row.label, "ハーネスのフォールバック")
      XCTAssertEqual(row.detail, "codex › claude")
      XCTAssertFalse(row.inherited)
      palette.render.selected = index
      palette.render.onDelete()
      XCTAssertEqual(store.snapshot().globalFallbackPriority, [gpt, opus], "root の ⌫ で優先順を消さない")
    }
  }

  func testRootSearchFindsFallbackRowByConditionLabels() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    for query in ["フォールバック", "退避しきい値", "従量課金枠"] {
      let palette = makePalette(context: makeContext(store: store))
      palette.render.query = query
      palette.render.onQueryChange()
      XCTAssertTrue(
        palette.render.rows.contains { $0.label == "ハーネスのフォールバック" },
        "「\(query)」でハーネスのフォールバックの行に当たる")
      palette.render.selected = try row("ハーネスのフォールバック", in: palette)
      palette.render.onActivate()
      XCTAssertTrue(palette.activeSubpalette is HarnessFallbackSubpaletteController)
    }
  }

  func testFallbackPickerSharesPrefixStrippingSearchAndPreservesOriginalModelIds() throws {
    let build = makePrefixSearchPickerBuilder()

    let full = build("")
    let fullPairs = zip(full.kinds, full.items.map(\.label))
    XCTAssertTrue(fullPairs.contains { $0.0 == .current && $0.1 == "opus-4-6" })
    XCTAssertTrue(fullPairs.contains { $0.0 == .info && $0.1 == "opus-4-7" }, "原本 ID で既登録を照合する")
    XCTAssertTrue(
      fullPairs.contains {
        $0.0 == .option(HarnessFallbackCandidate(kind: .agy, model: "agy-gemini-pro"))
          && $0.1 == "gemini-pro"
      })
    XCTAssertTrue(
      fullPairs.contains {
        $0.0 == .option(HarnessFallbackCandidate(kind: .agy, model: "claude-sonnet-4-6"))
          && $0.1 == "claude-sonnet-4-6"
      },
      "agy 配下の他 CLI 接頭辞は除去せず原本モデル ID を保つ")

    let nonHeaderLabels: (HarnessFallbackPickerRows.BuildResult) -> [String] = { result in
      zip(result.kinds, result.items.map(\.label)).filter { $0.0 != .header }.map(\.1)
    }
    XCTAssertEqual(
      nonHeaderLabels(build("opus")), ["opus-4-7", "opus-4-6", "beta-opus"],
      "除去後名称の前方一致を先頭へ安定分割する")
    XCTAssertEqual(nonHeaderLabels(build("claude-opus")), ["opus-4-7", "opus-4-6"])
    XCTAssertEqual(
      build("special").kinds.filter { $0 != .header },
      [.option(HarnessFallbackCandidate(kind: .claude, model: "claude-x1"))])
    XCTAssertEqual(
      nonHeaderLabels(build("gemini")), ["gemini-pro", "beta-gemini"],
      "agy 複数プール分割時も除去後名称の前方一致を優先する")

    let custom = build("claude claude-new-1")
    let createPair = try XCTUnwrap(
      zip(custom.kinds, custom.items.map(\.label)).first {
        $0.0 == .create(HarnessFallbackCandidate(kind: .claude, model: "claude-new-1"))
      })
    XCTAssertEqual(createPair.1, "claude に「claude-new-1」を追加", "任意 ID 追加行は原本モデル ID を保つ")
  }

  private func makePrefixSearchPickerBuilder(
    chain: [HarnessFallbackCandidate] = [
      HarnessFallbackCandidate(kind: .claude, model: "claude-opus-4-6", note: "設計"),
      HarnessFallbackCandidate(kind: .claude, model: "claude-opus-4-7", note: "実装"),
    ],
    mode: HarnessFallbackPickerRows.Mode = .replace(0)
  ) -> (String) -> HarnessFallbackPickerRows.BuildResult {
    let claudeOptions = [
      HarnessModelCatalogOption(
        value: "beta-opus", displayName: "Beta Opus", displayValue: "beta-opus"),
      HarnessModelCatalogOption(
        value: "claude-opus-4-7", displayName: "Flagship", displayValue: "claude-opus-4-7"),
      HarnessModelCatalogOption(
        value: "claude-opus-4-6", displayName: "Legacy", displayValue: "claude-opus-4-6"),
      HarnessModelCatalogOption(
        value: "claude-x1", displayName: "Special Alpha", displayValue: "claude-x1"),
    ]
    let agyOptions = [
      HarnessModelCatalogOption(
        value: "agy-gemini-pro", displayName: "Gemini Pro", displayValue: "agy-gemini-pro"),
      HarnessModelCatalogOption(
        value: "beta-gemini", displayName: "Beta Gemini", displayValue: "beta-gemini"),
      HarnessModelCatalogOption(
        value: "claude-sonnet-4-6", displayName: "Claude Sonnet", displayValue: "claude-sonnet-4-6"),
    ]
    let catalog = HarnessModelCatalog.build(
      adapterStatuses: HarnessFallbackFixtures.statuses(),
      resolvedOptions: [
        .claude: HarnessModelCatalogResolvedOptions(source: .cached, options: claudeOptions),
        .codex: .empty,
        .agy: HarnessModelCatalogResolvedOptions(source: .cached, options: agyOptions),
      ])
    let agyQuota = HarnessFallbackFixtures.quota(
      .agy,
      pools: [
        HarnessFallbackFixtures.pool("gemini", label: "Gemini Models", fiveHour: 20),
        HarnessFallbackFixtures.pool("claude-gpt", label: "Claude & GPT", fiveHour: 40),
      ])
    let policy = HarnessFallbackFixtures.policy(quotas: [agyQuota], available: nil)
    return { query in
      HarnessFallbackPickerRows.build(
        .init(
          query: query, chain: chain, mode: mode, catalog: catalog, probeStatuses: [:],
          canFetchModels: true, policy: policy, defaultEffort: { _ in nil },
          onOpenEfforts: { _ in }, l10n: LocalizationStore(language: .ja)))
    }
  }
}

extension SettingsPaletteHarnessFallbackTests {
  func testFallbackPickerSuppressesDuplicateCreateRowForStrippedDisplayName() throws {
    let opus47 = HarnessFallbackCandidate(kind: .claude, model: "claude-opus-4-7")
    let agySonnet = HarnessFallbackCandidate(kind: .agy, model: "claude-sonnet-4-6")

    let unregistered = makePrefixSearchPickerBuilder(chain: [], mode: .add)
    for query in ["claude opus-4-7", "claude OPUS-4-7"] {
      XCTAssertEqual(
        unregistered(query).kinds.filter { $0 != .header }, [.option(opus47)],
        "未登録の「\(query)」は正規候補行のみを出し偽の任意 ID 追加行を出さない")
    }
    for query in ["agy claude-sonnet-4-6", "agy CLAUDE-SONNET-4-6"] {
      XCTAssertEqual(
        unregistered(query).kinds.filter { $0 != .header }, [.option(agySonnet)],
        "agy 配下の「\(query)」は既存一致で偽の任意 ID 追加行を出さない")
    }
    XCTAssertEqual(
      unregistered("claude opus-9-9").kinds.filter { $0 != .header },
      [.create(HarnessFallbackCandidate(kind: .claude, model: "opus-9-9"))],
      "対照: 候補に存在しないモデル名は任意 ID 追加行を出す")

    let registered = makePrefixSearchPickerBuilder(chain: [opus47], mode: .add)
    for query in ["claude opus-4-7", "claude OPUS-4-7"] {
      let result = registered(query)
      XCTAssertEqual(result.kinds.filter { $0 != .header }, [.info], "既登録の「\(query)」は偽追加行を出さない")
      XCTAssertTrue(result.items.allSatisfy { !$0.enabled })
    }

    let store = HarnessConfigStore.open()
    defer { store.close() }
    try store.setGlobalFallbackPriority([opus47])
    let claudeCached = HarnessModelCatalogResolvedOptions(
      source: .cached,
      options: [
        HarnessModelCatalogOption(
          value: "claude-opus-4-7", displayName: "Flagship", displayValue: "claude-opus-4-7")
      ])
    let palette = open(
      context: makeContext(
        store: store,
        resolveModelOptions: { $0 == .claude ? claudeCached : .empty }))
    palette.render.selected = try row("候補を追加", in: palette)
    palette.render.onActivate()

    for query in ["claude opus-4-7", "claude OPUS-4-7"] {
      palette.render.query = query
      palette.render.onQueryChange()
      XCTAssertNil(palette.render.firstEnabledRowIndex, "既登録の「\(query)」では有効行が自動選択されない")
      palette.render.onActivate()
      XCTAssertEqual(
        store.snapshot().fallback.globalChain, [opus47], "既登録の「\(query)」で偽 ID を誤登録しない")
      XCTAssertTrue(palette.render.fieldVisible, "誤登録でピッカーが閉じない")
    }

    palette.render.query = "claude opus-9-9"
    palette.render.onQueryChange()
    XCTAssertNotNil(palette.render.firstEnabledRowIndex, "対照: 候補外 ID は任意 ID 追加行が選ばれる")
    palette.render.onActivate()
    XCTAssertEqual(
      store.snapshot().fallback.globalChain,
      [opus47, HarnessFallbackCandidate(kind: .claude, model: "opus-9-9")])
    XCTAssertFalse(palette.render.fieldVisible)
  }
}
