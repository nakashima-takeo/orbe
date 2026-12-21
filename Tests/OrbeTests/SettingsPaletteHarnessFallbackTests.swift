import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 設定パレット「ハーネスのフォールバック」——全体の優先順の追加・並べ替え・削除と workspace の上書き、切替条件
/// 2 項目の循環と上書き解除、設定 DB が使えないときに優先順だけを編集不可にする境界、root 検索での到達——を守る。
///
/// 壊れると何が起きるか: `⌥↑↓` / `⌫` が別の行や設定 DB に効かない、workspace の編集がグローバルの優先順を書き換える、
/// 設定 DB の故障で `settings.json` 側の切替条件まで変えられなくなる、root の検索で切替条件に辿り着けない。
@MainActor
final class SettingsPaletteHarnessFallbackTests: OrbeTestCase {
  private let workspaceId = UUID()
  private let opus = HarnessFallbackCandidate(kind: .claude, model: "claude-opus-4-6")
  private let gpt = HarnessFallbackCandidate(kind: .codex, model: "gpt-5.4")

  private func makeContext(
    store: HarnessConfigStore,
    resolveModelOptions:
      @escaping (HarnessAgentKind) -> HarnessModelCatalogResolvedOptions = { _ in .empty }
  ) -> HarnessSettingsContext {
    HarnessSettingsContext(
      configStore: store,
      workspaceId: workspaceId,
      workspaceName: "orbe-ws",
      workspaceRootPath: "",
      tabCwd: nil,
      repositoryTarget: nil,
      userRoot: TestScratch.caseDir.appendingPathComponent("fallback-user", isDirectory: true),
      scheduleDebounce: { _, _ in {} },
      copyToClipboard: { _ in },
      resolveModelOptions: resolveModelOptions)
  }

  private func open(
    context: HarnessSettingsContext?,
    scope: SettingsScope = .global,
    override: SettingsLayer = SettingsLayer()
  ) -> SettingsPaletteModel {
    let palette = SettingsPaletteModel(
      values: ScopedSettingsValues(scope: scope, override: override),
      fontNames: ["Menlo"],
      agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: .ja),
      harnessContext: context,
      workspaceId: workspaceId)
    palette.openHarnessFallback()
    return palette
  }

  private func row(
    _ label: String, in palette: SettingsPaletteModel,
    file: StaticString = #filePath, line: UInt = #line
  ) throws -> Int {
    try XCTUnwrap(
      palette.render.rows.firstIndex { $0.label.hasPrefix(label) }, "行「\(label)」が見つからない",
      file: file, line: line)
  }

  private func hasRow(_ label: String, in palette: SettingsPaletteModel) -> Bool {
    palette.render.rows.contains { $0.label.hasPrefix(label) }
  }

  private func addCandidate(_ query: String, in palette: SettingsPaletteModel) throws {
    palette.render.selected = try row("候補を追加", in: palette)
    palette.render.onActivate()
    palette.render.query = query
    palette.render.onQueryChange()
    palette.render.onActivate()
  }

  /// 追加は共通ピッカーから、並べ替えは `⌥↑↓`、削除は `⌫` で、どれも 1 操作ごとに設定 DB へ保存し選択が追従する。
  /// workspace スコープの編集は上書きを作ってからで、グローバルの優先順を変えない。
  func testPriorityEditsSaveImmediatelyAndWorkspaceOverrideKeepsGlobal() throws {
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

    XCTAssertTrue(palette.render.onTab(), "Tab で面全体のスコープを切り替える")
    XCTAssertEqual(palette.values.scope, .workspace)
    XCTAssertFalse(hasRow("候補を追加", in: palette), "未上書きの workspace は追加行を出さない")
    palette.render.selected = try row("この workspace で上書き", in: palette)
    palette.render.onActivate()
    XCTAssertEqual(store.snapshot().fallback.workspaceChains[workspaceId], [gpt], "上書きはグローバルのコピー")
    try addCandidate("claude claude-opus-4-6", in: palette)
    XCTAssertEqual(store.snapshot().fallback.workspaceChains[workspaceId], [gpt, opus])
    XCTAssertEqual(global(), [gpt], "workspace の編集はグローバルを変えない")
  }

  /// 切替条件は `Enter` / `→` で循環・反転して現在のスコープへ書き、workspace の上書きは `⌫` で解除する。
  func testConditionRowsCycleAndClearWorkspaceOverride() throws {
    let palette = open(context: nil, scope: .workspace)
    var applied: [(SettingChange, SettingsScope)] = []
    palette.onApply = { applied.append(($0, $1)) }

    palette.render.selected = try row("退避しきい値", in: palette)
    palette.render.onActivate()
    XCTAssertTrue(palette.render.onRight())
    XCTAssertEqual(palette.values.effHarnessFallbackThreshold, .percent90, "100% → 95% → 90% と循環する")
    XCTAssertTrue(palette.render.rows[palette.render.selected].label.hasPrefix("退避しきい値"))
    XCTAssertEqual(applied.map(\.1), [.workspace, .workspace])

    palette.render.selected = try row("従量課金枠", in: palette)
    palette.render.onActivate()
    XCTAssertEqual(palette.values.effHarnessFallbackOverage, .afterPlan)

    palette.render.selected = try row("退避しきい値", in: palette)
    palette.render.onDelete()
    XCTAssertFalse(palette.values.isOverriddenByWorkspace(.harnessFallbackThreshold))
    XCTAssertEqual(palette.values.effHarnessFallbackThreshold, .limitOnly, "解除でグローバルの値へ戻る")
    XCTAssertTrue(palette.values.isOverriddenByWorkspace(.harnessFallbackOverage))
  }

  /// 設定 DB が使えないときは優先順だけを失敗理由の行に置き換え、切替条件は編集できるまま残す。
  func testUnavailableDatabaseClosesOnlyPrioritySection() throws {
    let store = HarnessConfigStore.open()
    store.close()
    let palette = open(context: makeContext(store: store))
    var applied: [SettingChange] = []
    palette.onApply = { change, _ in applied.append(change) }

    XCTAssertTrue(palette.render.rows.contains { $0.failure }, "優先順の位置に失敗理由の行を出す")
    XCTAssertFalse(hasRow("候補を追加", in: palette))
    palette.render.selected = try row("退避しきい値", in: palette)
    palette.render.onActivate()
    XCTAssertEqual(palette.values.effHarnessFallbackThreshold, .percent95)
    XCTAssertEqual(applied.count, 1, "切替条件は設定 DB によらず書ける")
  }

  /// 優先順の面の `→` は候補の置換ピッカーと追加にだけ潜り、workspace の上書きの作成・解除は `Enter` だけで実行する。
  func testRightArrowDoesNotCreateOrClearWorkspaceOverride() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    try store.setGlobalFallbackPriority([opus], scope: .global)
    let palette = open(context: makeContext(store: store), scope: .workspace)
    let workspaceChain = { store.snapshot().fallback.workspaceChains[self.workspaceId] }

    palette.render.selected = try row("この workspace で上書き", in: palette)
    XCTAssertFalse(palette.render.onRight())
    XCTAssertNil(workspaceChain(), "→ では上書きを作らない")
    palette.render.onActivate()
    XCTAssertEqual(workspaceChain(), [opus])

    palette.render.selected = try row("グローバルを継承に戻す", in: palette)
    XCTAssertFalse(palette.render.onRight())
    XCTAssertEqual(workspaceChain(), [opus], "→ では上書きを解除しない")
    palette.render.onActivate()
    XCTAssertNil(workspaceChain())
  }

  /// root の集約行は編集中スコープの実効優先順を要約する。global では workspace の上書き（優先順・切替条件）に注記を
  /// 添えて `⌫` を効かせず、workspace では `⌫` 1 回で優先順と切替条件の上書きをまとめて解除して継承表示へ戻す。
  func testRootRowSummarizesNotesAndClearsWorkspaceOverridesAtOnce() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    try store.setGlobalFallbackPriority([opus], scope: .global)
    try store.setGlobalFallbackPriority([gpt, opus], scope: .workspace(workspaceId))
    var override = SettingsLayer()
    override[SettingKeys.harnessFallbackThreshold] = .percent90
    func root(_ scope: SettingsScope) -> SettingsPaletteModel {
      SettingsPaletteModel(
        values: ScopedSettingsValues(scope: scope, override: override), fontNames: ["Menlo"],
        agents: ["claude", "codex", "agy"], localization: LocalizationStore(language: .ja),
        harnessContext: makeContext(store: store), workspaceId: workspaceId)
    }
    let workspaceChain = { store.snapshot().fallback.workspaceChains[self.workspaceId] }

    let global = root(.global)
    let globalIndex = try XCTUnwrap(global.rootRowIndex(for: .harnessFallback))
    XCTAssertEqual(global.render.rows[globalIndex].label, "ハーネスのフォールバック  claude")
    XCTAssertEqual(global.render.rows[globalIndex].detail, "（この WS で上書き）")
    XCTAssertFalse(global.render.rows[globalIndex].inherited)
    global.render.selected = globalIndex
    global.render.onDelete()
    XCTAssertEqual(workspaceChain(), [gpt, opus], "global スコープの ⌫ は何も解除しない")
    XCTAssertTrue(global.values.isOverriddenByWorkspace(.harnessFallbackThreshold))

    let workspace = root(.workspace)
    var applied: [SettingChange] = []
    workspace.onApply = { change, _ in applied.append(change) }
    let index = try XCTUnwrap(workspace.rootRowIndex(for: .harnessFallback))
    XCTAssertEqual(workspace.render.rows[index].label, "ハーネスのフォールバック  codex › claude")
    XCTAssertFalse(workspace.render.rows[index].inherited)
    XCTAssertNil(workspace.render.rows[index].detail)
    workspace.render.selected = index
    workspace.render.onDelete()
    XCTAssertNil(workspaceChain(), "優先順の上書きを解除する")
    XCTAssertFalse(workspace.values.isOverriddenByWorkspace(.harnessFallbackThreshold))
    XCTAssertEqual(applied.count, 1, "切替条件の上書きも同じ ⌫ で解除する")
    XCTAssertEqual(workspace.render.rows[index].label, "ハーネスのフォールバック  claude")
    XCTAssertTrue(workspace.render.rows[index].inherited)
    XCTAssertEqual(workspace.render.rows[index].detail, "（継承）")

    workspace.render.selected = index
    workspace.render.onDelete()
    XCTAssertEqual(applied.count, 1, "上書きが無ければ 2 回目の ⌫ は何もしない")
    XCTAssertEqual(store.snapshot().fallback.globalChain, [opus], "グローバルの優先順は変えない")
  }

  /// root の検索は面の名前に加えて切替条件 2 項目のラベルでも集約行に当たり、Enter でその面へ入る。
  func testRootSearchFindsFallbackRowByConditionLabels() throws {
    for query in ["フォールバック", "退避しきい値", "従量課金枠"] {
      let palette = SettingsPaletteModel(
        values: ScopedSettingsValues(), fontNames: ["Menlo"], agents: ["claude", "codex", "agy"],
        localization: LocalizationStore(language: .ja))
      palette.render.query = query
      palette.render.onQueryChange()
      XCTAssertTrue(
        palette.render.rows.contains { $0.label.hasPrefix("ハーネスのフォールバック") },
        "「\(query)」で集約行に当たる")
      palette.render.selected = try row("ハーネスのフォールバック", in: palette)
      palette.render.onActivate()
      XCTAssertTrue(palette.activeSubpalette is HarnessFallbackSubpaletteController)
    }
  }

  /// フォールバック候補ピッカーはモデルポップオーバーと同じ `<cli>-` 接頭辞除去と共有検索（原本 ID・除去後名称・
  /// `displayName`・前方一致優先、`agy` 複数プール分割含む）を用い、登録・比較・任意 ID 追加行では原本モデル ID を保つ。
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
    XCTAssertTrue(createPair.1.contains("claude-new-1"), "任意 ID 追加行は原本モデル ID を保つ")
  }

  private func makePrefixSearchPickerBuilder(
    chain: [HarnessFallbackCandidate] = [
      HarnessFallbackCandidate(kind: .claude, model: "claude-opus-4-6"),
      HarnessFallbackCandidate(kind: .claude, model: "claude-opus-4-7"),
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
          canFetchModels: true, policy: policy, l10n: LocalizationStore(language: .ja)))
    }
  }
}

extension SettingsPaletteHarnessFallbackTests {
  /// `<CLI> <除去後表示名>` 入力時は未登録でも既登録でも偽の任意 ID 追加行を出さず、既登録時の `firstEnabled`
  /// 自動選択による誤登録を防ぐ。候補外のモデル名は従来通り任意 ID 追加行を出し、`agy` 配下の他 CLI 接頭辞モデルも
  /// 原本 ID 一致で偽追加行を出さない。
  func testFallbackPickerSuppressesDuplicateCreateRowForStrippedDisplayName() throws {
    let opus47 = HarnessFallbackCandidate(kind: .claude, model: "claude-opus-4-7")
    let agySonnet = HarnessFallbackCandidate(kind: .agy, model: "claude-sonnet-4-6")

    // 1. 未登録: 除去後表示名（大小違い含む）と agy 配下原本 ID のいずれも正規候補行のみで偽の任意 ID 追加行を出さない。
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

    // 2. 既登録: 除去後表示名入力で偽の任意 ID 追加行が出ず、実パレット経由でも firstEnabled 自動選択・誤登録が起きない。
    let registered = makePrefixSearchPickerBuilder(chain: [opus47], mode: .add)
    for query in ["claude opus-4-7", "claude OPUS-4-7"] {
      let result = registered(query)
      XCTAssertEqual(result.kinds.filter { $0 != .header }, [.info], "既登録の「\(query)」は偽追加行を出さない")
      XCTAssertTrue(result.items.allSatisfy { !$0.enabled })
    }

    let store = HarnessConfigStore.open()
    defer { store.close() }
    try store.setGlobalFallbackPriority([opus47], scope: .global)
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
