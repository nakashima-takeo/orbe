import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// 設定パレット「ハーネスのフォールバック」の flow（root → 優先順 → 共通ピッカー → 切替条件 → workspace の継承と上書き
/// → ホバー操作 → 設定 DB 不可）。
extension DesignFlowSnapshotTests {
  func testSettingsPaletteHarnessFallback() throws {
    let env = try makeFallbackFlowEnv()
    defer { env.configStore.close() }
    let broken = HarnessConfigStore.open()
    broken.close()
    let brokenPalette = makeFallbackFlowPalette(context: env.context(broken))
    var shown: FallbackFlowScene = .palette(env.palette)
    let settings = env.palette
    let entryIdx = try XCTUnwrap(settings.rootRowIndex(for: .harnessFallback))
    let stage = NSSize(width: 560, height: 500)

    try flow(
      "settings_palette_harness_fallback", size: stage,
      render: { fallbackFlowView(shown, canvas: stage) },
      appearances: [true, false],
      steps: [
        ("root", { settings.render.selected = entryIdx }),
        ("priority", { settings.render.onActivate() }),
        ("picker", { self.activateFallbackRow("候補を追加", in: settings) }),
        ("picker_query", { self.typeFallbackQuery("gpt", in: settings) }),
        ("picker_closed", { settings.render.onEscape() }),
        ("threshold_cycled", { self.activateFallbackRow("退避しきい値", in: settings) }),
        ("ws_inherited", { _ = settings.render.onTab() }),
        ("ws_override", { self.activateFallbackRow("この workspace で上書き", in: settings) }),
        ("hover_actions", { shown = .hoverActions }),
        (
          "database_unavailable",
          {
            brokenPalette.openHarnessFallback()
            shown = .palette(brokenPalette)
          }
        ),
      ])
  }

  private enum FallbackFlowScene {
    case palette(SettingsPaletteModel)
    case hoverActions
  }

  private struct FallbackFlowEnv {
    let configStore: HarnessConfigStore
    let palette: SettingsPaletteModel
    let context: (HarnessConfigStore) -> HarnessSettingsContext
  }

  private func fallbackFlowView(_ scene: FallbackFlowScene, canvas: NSSize) -> AnyView {
    let l10n = LocalizationStore(language: .ja)
    switch scene {
    case .palette(let model):
      return AnyView(
        paletteSnapshot(model.render, canvas: canvas).environment(\.localization, l10n))
    case .hoverActions:
      return AnyView(
        HarnessFallbackHoverActionsShot(l10n: l10n)
          .frame(width: canvas.width, height: canvas.height)
          .background(Color.theme.bgSunken)
          .environment(\.localization, l10n))
    }
  }

  private func activateFallbackRow(_ label: String, in settings: SettingsPaletteModel) {
    guard let idx = settings.render.rows.firstIndex(where: { $0.label.hasPrefix(label) }) else {
      XCTFail("行「\(label)」が見つからない")
      return
    }
    settings.render.selected = idx
    settings.render.onActivate()
  }

  private func typeFallbackQuery(_ query: String, in settings: SettingsPaletteModel) {
    settings.render.query = query
    settings.render.onQueryChange()
  }

  private func makeFallbackFlowPalette(context: HarnessSettingsContext) -> SettingsPaletteModel {
    var global = SettingsLayer()
    global[SettingKeys.harnessFallbackThreshold] = .percent95
    return SettingsPaletteModel(
      values: ScopedSettingsValues(global: global),
      fontNames: ["Menlo"],
      agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: .ja),
      harnessContext: context)
  }

  /// 3 CLI とも導入済みで、優先順は `claude › codex › agy`、`agy` の Gemini 枠を温存中にした環境。
  private func makeFallbackFlowEnv() throws -> FallbackFlowEnv {
    let root = TestScratch.caseDir.appendingPathComponent(
      "flow-fallback-\(UUID().uuidString)", isDirectory: true)
    let adaptersDir = root.appendingPathComponent("adapters", isDirectory: true)
    let pathDir = root.appendingPathComponent("bin", isDirectory: true)
    let dbDir = root.appendingPathComponent("db", isDirectory: true)
    let fm = FileManager.default
    for dir in [adaptersDir, pathDir, dbDir] {
      try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    for kind in HarnessAgentKind.allCases {
      let url = pathDir.appendingPathComponent(kind.pathExecutable)
      try Data("#!/bin/sh\nexit 0\n".utf8).write(to: url)
      try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }
    let resolver = HarnessAdapterResolver(
      adaptersFolder: { adaptersDir }, pathProvider: { pathDir.path })
    let usageStore = DesignSceneFixtures.harnessPreviewUsageStore(
      pools: DesignSceneFixtures.harnessFallbackPreviewQuotaPools())
    let options: [HarnessAgentKind: [String]] = [
      .claude: ["claude-opus-4-7", "claude-sonnet-4-6"],
      .codex: ["gpt-5.4", "gpt-5.4-mini"],
      .agy: ["gemini-4-neon", "claude-sonnet-4-6"],
    ]
    let resolveOptions: (HarnessAgentKind) -> HarnessModelCatalogResolvedOptions = { kind in
      let values = options[kind] ?? []
      let choice = HarnessModelChoice(
        configId: "model", currentValue: values.first ?? "",
        options: values.map { HarnessACPSelectOption(value: $0, name: $0) })
      return HarnessModelCatalogResolvedOptions(
        source: .cached, options: HarnessModelCatalog.sanitizeOptions(from: choice))
    }
    let workspaceId = UUID()
    let context: (HarnessConfigStore) -> HarnessSettingsContext = { store in
      HarnessSettingsContext(
        configStore: store, workspaceId: workspaceId, workspaceName: "orbe",
        workspaceRootPath: "", tabCwd: nil, repositoryTarget: nil, adapterResolver: resolver,
        userRoot: root.appendingPathComponent("user", isDirectory: true),
        resolveModelOptions: resolveOptions, usageStore: usageStore)
    }

    let configStore = HarnessConfigStore.open(folder: dbDir)
    try configStore.setGlobalFallbackPriority(
      [
        HarnessFallbackCandidate(kind: .claude, model: "claude-opus-4-7"),
        HarnessFallbackCandidate(kind: .codex, model: "gpt-5.4"),
        HarnessFallbackCandidate(kind: .agy, model: "gemini-4-neon"),
      ],
      scope: .global)
    try configStore.setPoolReserved(true, kind: .agy, poolId: "gemini")
    return FallbackFlowEnv(
      configStore: configStore, palette: makeFallbackFlowPalette(context: context(configStore)),
      context: context)
  }
}

/// ホバー中の候補行（評価結果を隠し、行末に上へ・下へ・削除を出す）。行のホバーは `SelectableRow` の内部状態で
/// 撮影から駆動できないため、同じ部品をホバー中の環境値と選択の塗りでカード面に並べる。
private struct HarnessFallbackHoverActionsShot: View {
  let l10n: LocalizationStore

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      row(
        number: 1, candidate: .init(kind: .claude, model: "claude-opus-4-7"),
        status: HarnessFallbackStatusText(text: "上限 (42m)", tone: .danger), hovered: true)
      row(
        number: 2, candidate: .init(kind: .codex, model: "gpt-5.4"),
        status: HarnessFallbackStatusText(text: "5h 12%", tone: .subtle), hovered: false)
    }
    .padding(Theme.Space.step)
    .background(
      RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
        .fill(Color.theme.bgBase)
    )
    .padding(Theme.Space.phrase)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
  }

  private func row(
    number: Int, candidate: HarnessFallbackCandidate, status: HarnessFallbackStatusText,
    hovered: Bool
  ) -> some View {
    HStack(spacing: Theme.Space.step) {
      HarnessPriorityRowView(
        number: number, candidate: candidate, isLive: !hovered, isUsable: !hovered,
        status: status)
      if hovered {
        HarnessPriorityRowActions(
          canMoveUp: false, canMoveDown: true, l10n: l10n,
          onMoveUp: {}, onMoveDown: {}, onRemove: {})
      }
    }
    .padding(.horizontal, Theme.Space.span)
    .padding(.vertical, Theme.Space.tick)
    .background(
      RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
        .fill(hovered ? Color.theme.selectionFill : .clear)
    )
    .environment(\.paletteRowHovered, hovered)
  }
}
