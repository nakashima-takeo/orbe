import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension DesignFlowSnapshotTests {
  func testSettingsPaletteHarnessFallback() throws {
    let env = try makeFallbackFlowEnv()
    defer { env.configStore.close() }
    let broken = HarnessConfigStore.open()
    broken.close()
    let brokenPalette = makeFallbackFlowPalette(context: env.context(broken))
    var shown: FallbackFlowScene = .palette(env.palette)
    let settings = env.palette
    let entryIdx = try XCTUnwrap(settings.rootRowIndex(for: .subpalette(.harnessFallback)))
    let stage = NSSize(width: 560, height: 500)

    try flow(
      "settings_palette_harness_fallback", size: stage,
      render: { fallbackFlowView(shown, canvas: stage) },
      appearances: [true, false],
      steps: [
        ("root", { settings.render.selected = entryIdx }),
        ("priority", { settings.render.onActivate() }),
        ("picker", { self.activateFallbackRow("候補を追加", in: settings) }),
        ("effort_list", { self.openFallbackEfforts(in: settings) }),
        ("effort_moved", { (0..<2).forEach { _ in settings.render.onDown() } }),
        ("effort_saved", { settings.render.onActivate() }),
        ("effort_unset", { settings.render.onDown() }),
        ("effort_list_codex", { self.openFallbackEfforts(in: settings) }),
        ("effort_closed", { settings.render.onLeft() }),
        ("picker_query", { self.typeFallbackQuery("gpt", in: settings) }),
        ("picker_closed", { settings.render.onEscape() }),
        ("picker_replace", { self.activateFallbackRow("claude-opus-4-7", in: settings) }),
        ("effort_list_saved", { self.openFallbackEfforts(in: settings) }),
        ("effort_list_closed", { (0..<2).forEach { _ in settings.render.onEscape() } }),
        ("note_editor", { self.openFallbackNoteEditor("claude-opus-4-7", in: settings) }),
        ("note_editor_error", { self.overflowFallbackNote(in: settings) }),
        ("note_editor_closed", { settings.render.onEscape() }),
        ("threshold_cycled", { self.activateFallbackRow("退避しきい値", in: settings) }),
        ("hover_actions", { shown = .hoverActions }),
        (
          "database_unavailable",
          {
            brokenPalette.openSubpalette(.harnessFallback)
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

  private func openFallbackNoteEditor(_ label: String, in settings: SettingsPaletteModel) {
    guard let idx = settings.render.rows.firstIndex(where: { $0.label.hasPrefix(label) }) else {
      XCTFail("行「\(label)」が見つからない")
      return
    }
    settings.render.selected = idx
    XCTAssertTrue(settings.render.onRight())
  }

  private func openFallbackEfforts(in settings: SettingsPaletteModel) {
    XCTAssertTrue(settings.render.onRight())
    guard let controller = settings.activeSubpalette as? HarnessFallbackSubpaletteController,
      case .efforts(let list) = controller.editor.activeSubView
    else {
      XCTFail("effort の一覧が開いていない")
      return
    }
    pumpMain(until: { list.editor.content.rows.first?.note != nil }, "CLI の設定の値")
    nextTurn()
  }

  private func overflowFallbackNote(in settings: SettingsPaletteModel) {
    guard let controller = settings.activeSubpalette as? HarnessFallbackSubpaletteController,
      case .note(let model) = controller.editor.activeSubView
    else {
      XCTFail("用途メモの編集面が開いていない")
      return
    }
    model.draft = String(repeating: "設計と調査。", count: 40)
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

  private func makeFallbackFlowProbeStore() -> HarnessModelProbeStore {
    let provider = StubHarnessModelProbeProvider()
    provider.cliEfforts.set([
      "claude-opus-4-7": "xhigh", "claude-sonnet-4-6": "default", "gpt-5.4-mini": "max",
    ])
    let probeStore = HarnessModelProbeStore(provider: provider)
    probeStore.canLaunchCLI = { _ in true }
    let claudeEfforts = HarnessEffortCandidates(
      options: HarnessEffortScene.claudeEfforts, recommended: "medium")
    let codexEfforts = HarnessEffortCandidates(
      options: HarnessEffortScene.codexEfforts, recommended: "medium")
    probeStore.effortCatalog.recordFetched(
      ["claude-opus-4-7": claudeEfforts, "claude-sonnet-4-6": claudeEfforts], for: .claude,
      startedAt: .now)
    probeStore.effortCatalog.recordFetched(
      ["gpt-5.4": codexEfforts, "gpt-5.4-mini": codexEfforts], for: .codex, startedAt: .now)
    return probeStore
  }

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
    let probeStore = makeFallbackFlowProbeStore()
    let workspaceId = UUID()
    let context: (HarnessConfigStore) -> HarnessSettingsContext = { store in
      HarnessSettingsContext(
        configStore: store, workspaceId: workspaceId, workspaceName: "orbe",
        repositoryTarget: nil, adapterResolver: resolver,
        userRoot: root.appendingPathComponent("user", isDirectory: true),
        resolveModelOptions: resolveOptions, usageStore: usageStore, modelProbeStore: probeStore)
    }

    let configStore = HarnessConfigStore.open(folder: dbDir)
    try configStore.setGlobalFallbackPriority(
      [
        HarnessFallbackCandidate(kind: .claude, model: "claude-opus-4-7", note: "設計・複雑な調査"),
        HarnessFallbackCandidate(kind: .codex, model: "gpt-5.4"),
        HarnessFallbackCandidate(
          kind: .agy, model: "gemini-4-neon",
          note: "大規模コード読解。リポジトリ全体の構造把握と、複数モジュールにまたがる依存関係の洗い出しで使う"),
      ])
    try configStore.setPoolReserved(true, kind: .agy, poolId: "gemini")
    try configStore.setDefaultEffort("high", kind: .claude, model: "claude-opus-4-7")
    return FallbackFlowEnv(
      configStore: configStore, palette: makeFallbackFlowPalette(context: context(configStore)),
      context: context)
  }
}

private struct HarnessFallbackHoverActionsShot: View {
  let l10n: LocalizationStore

  private static let note = "設計方針の検討と複雑な調査。広い範囲のコードを読み解いて根本原因を特定する場面で使う"

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      row(
        number: 1, candidate: .init(kind: .claude, model: "claude-opus-4-7", note: Self.note),
        effort: "high",
        status: HarnessFallbackStatusText(text: "上限 (42m)", tone: .danger), hovered: true)
      row(
        number: 2, candidate: .init(kind: .claude, model: "claude-sonnet-4-6", note: Self.note),
        status: HarnessFallbackStatusText(text: "5h 34%", tone: .subtle), hovered: false)
      row(
        number: 3, candidate: .init(kind: .codex, model: "gpt-5.4"),
        status: HarnessFallbackStatusText(text: "5h 12%", tone: .subtle), hovered: true)
      row(
        number: 4, candidate: .init(kind: .agy, model: "gemini-4-neon"),
        status: HarnessFallbackStatusText(text: "温存", tone: .subtle), hovered: false)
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
    number: Int, candidate: HarnessFallbackCandidate, effort: String? = nil,
    status: HarnessFallbackStatusText, hovered: Bool
  ) -> some View {
    HarnessPriorityRowView(
      number: number, candidate: candidate, effort: effort, isLive: number == 2,
      isUsable: number != 1, status: status
    )
    .padding(.vertical, 5)
    .padding(.horizontal, Theme.Space.step + Theme.Space.hair)
    .overlay(alignment: .topTrailing) {
      if hovered {
        HarnessPriorityRowActions(
          canMoveUp: number > 1, canMoveDown: true, l10n: l10n,
          onEditNote: {}, onMoveUp: {}, onMoveDown: {}, onRemove: {}
        )
        .padding(.top, 5)
        .padding(.trailing, Theme.Space.step + Theme.Space.hair)
      }
    }
    .background(
      RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
        .fill(hovered ? Color.theme.selectionFill : .clear)
    )
    .environment(\.paletteRowHovered, hovered)
  }
}
