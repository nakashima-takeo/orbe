import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// ハーネスの既定モデル設定（root 集約行・1 段目 CLI 一覧・2 段目モデル選択/自由入力面）の gallery。
extension DesignGallerySnapshotTests {
  func renderDefaultModelsGallery(
    env: AdaptersGalleryEnv, l10n: LocalizationStore, rootStage: NSSize, dir: URL
  ) throws {
    let subStage = NSSize(width: 500, height: 340)
    var global = SettingsLayer()
    global[SettingKeys.fontSize] = 14
    global[SettingKeys.harnessDefaultModelClaude] = "claude-opus-4-6"
    var override = SettingsLayer()
    override[SettingKeys.harnessDefaultModelCodex] = "gpt-5.4"
    let catalog = makeDefaultModelsGalleryCatalog()
    func shot(_ p: SettingsPaletteModel, _ size: NSSize, _ name: String) throws {
      try writePNG(
        paletteSnapshot(p.render, canvas: size).environment(\.localization, l10n),
        size: size, name: name, dir: dir)
    }

    let rootGl = makeAdaptersGalleryPalette(
      env: env, scope: .global, global: global, override: override, catalog: catalog)
    rootGl.render.selected = rootGl.rootRowIndex(for: .harnessDefaultModels) ?? 0
    try shot(rootGl, rootStage, "palette_settings_root_harness_default_models.png")

    let rootWs = makeAdaptersGalleryPalette(
      env: env, scope: .workspace, global: global, override: SettingsLayer(), catalog: catalog)
    rootWs.render.selected = rootWs.rootRowIndex(for: .harnessDefaultModels) ?? 0
    try shot(rootWs, rootStage, "palette_settings_root_harness_default_models_ws.png")

    let listGl = makeAdaptersGalleryPalette(
      env: env, scope: .global, global: global, override: override, catalog: catalog)
    listGl.drillIntoHarnessDefaultModels()
    try shot(listGl, subStage, "palette_settings_harness_default_models_list.png")

    let listWs = makeAdaptersGalleryPalette(
      env: env, scope: .workspace, global: global, override: override, catalog: catalog)
    listWs.drillIntoHarnessDefaultModels()
    try shot(listWs, subStage, "palette_settings_harness_default_models_list_ws.png")

    try renderDefaultModelPickerGallery(
      env: env, l10n: l10n, stage: subStage, catalog: catalog, dir: dir)
  }

  private func renderDefaultModelPickerGallery(
    env: AdaptersGalleryEnv, l10n: LocalizationStore, stage: NSSize,
    catalog: @escaping (EffectiveSettings) -> HarnessModelCatalogSnapshot, dir: URL
  ) throws {
    var global = SettingsLayer()
    global[SettingKeys.harnessDefaultModelClaude] = "claude-opus-4-6"
    var override = SettingsLayer()
    override[SettingKeys.harnessDefaultModelCodex] = "gpt-5.4"
    func shot(
      _ p: SettingsPaletteModel, _ name: String, localization: LocalizationStore = l10n
    ) throws {
      try writePNG(
        paletteSnapshot(p.render, canvas: stage).environment(\.localization, localization),
        size: stage, name: name, dir: dir)
    }

    let cachedPicker = makeAdaptersGalleryPalette(
      env: env, scope: .global, global: global, override: override, catalog: catalog)
    cachedPicker.drillIntoHarnessDefaultModels()
    cachedPicker.drillIntoHarnessDefaultModel(.claude)
    try shot(cachedPicker, "palette_settings_harness_default_model_picker.png")

    var wsOverride = override
    wsOverride[SettingKeys.harnessDefaultModelClaude] = "claude-sonnet-4-5"
    for language in [Language.ja, .en] {
      let wsL10n = LocalizationStore(language: language)
      let wsPicker = makeAdaptersGalleryPalette(
        env: env, scope: .workspace, global: global, override: wsOverride, language: language,
        catalog: catalog)
      wsPicker.drillIntoHarnessDefaultModels()
      wsPicker.drillIntoHarnessDefaultModel(.claude)
      let suffix = language == .ja ? "" : "_en"
      try shot(
        wsPicker, "palette_settings_harness_default_model_picker_ws\(suffix).png",
        localization: wsL10n)
    }

    let uncached = makeAdaptersGalleryPalette(
      env: env, scope: .global, global: global, override: override, catalog: catalog)
    uncached.drillIntoHarnessDefaultModels()
    uncached.drillIntoHarnessDefaultModel(.agy)
    try shot(uncached, "palette_settings_harness_default_model_picker_uncached.png")

    uncached.render.query = "agy-pro-1"
    uncached.render.onQueryChange()
    try shot(uncached, "palette_settings_harness_default_model_picker_create.png")

    uncached.render.query = "bad\u{202E}model"
    uncached.render.onQueryChange()
    try shot(uncached, "palette_settings_harness_default_model_picker_error.png")
  }

  private func makeDefaultModelsGalleryCatalog()
    -> (EffectiveSettings) -> HarnessModelCatalogSnapshot
  {
    let claudeOpts = [
      HarnessModelCatalogOption(
        value: "claude-opus-4-6", displayName: "Claude Opus 4.6", displayValue: "claude-opus-4-6"),
      HarnessModelCatalogOption(
        value: "claude-sonnet-4-5", displayName: "Claude Sonnet 4.5",
        displayValue: "claude-sonnet-4-5"),
      HarnessModelCatalogOption(
        value: "claude-haiku-4-5", displayName: "Claude Haiku 4.5",
        displayValue: "claude-haiku-4-5"),
    ]
    let status: (HarnessAgentKind, Bool) -> HarnessAdapterStatus = { kind, ok in
      HarnessAdapterStatus(
        kind: kind, customCommand: nil, managedState: .notInstalled,
        detectedPath: ok ? "/usr/bin/\(kind.pathExecutable)" : nil,
        nodeToolchain: HarnessNodeToolchain(node: "/usr/bin/node", npm: "/usr/bin/npm"),
        activeSource: ok
          ? .shellPATH(executable: "/usr/bin/\(kind.pathExecutable)", arguments: kind.pathArguments)
          : nil,
        updateState: nil, resolutionError: ok ? nil : .adapterNotInstalled(kind))
    }
    return { settings in
      HarnessModelCatalog.build(
        settings: settings,
        adapterStatuses: [
          .claude: status(.claude, true), .codex: status(.codex, true), .agy: status(.agy, false),
        ],
        resolvedOptions: [
          .claude: HarnessModelCatalogResolvedOptions(source: .cached, options: claudeOpts),
          .codex: .empty, .agy: .empty,
        ])
    }
  }
}
