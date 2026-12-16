import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// `harness-default-agent` と ACP アダプタ設定（一覧・CLI 詳細・不定進捗・エラー・カスタムコマンド編集）の gallery。
extension DesignGallerySnapshotTests {
  private struct AdaptersGalleryEnv {
    let adaptersDir: URL
    let pathDir: URL
    let configStore: HarnessConfigStore
    let resolver: HarnessAdapterResolver
    let coordinator: HarnessAdapterCoordinator
    let repoDir: URL
    let repoTarget: HarnessRepositoryTarget
  }

  func renderHarnessAdaptersGallerySnapshots(dir: URL) throws {
    let env = try makeAdaptersGalleryEnv()
    defer { env.configStore.close() }

    let l10n = LocalizationStore(language: .ja)
    let rootStage = NSSize(width: 500, height: 520)
    let listStage = NSSize(width: 520, height: 520)
    let detailStage = NSSize(width: 520, height: 640)
    let errorDetailStage = NSSize(width: 520, height: 700)

    try renderDefaultAgentGallery(env: env, l10n: l10n, rootStage: rootStage, dir: dir)
    try renderDefaultModelsGallery(env: env, l10n: l10n, rootStage: rootStage, dir: dir)
    try renderAdaptersListAndDetailGallery(
      env: env, l10n: l10n, listStage: listStage, detailStage: detailStage, dir: dir)
    try renderAdaptersProgressAndErrorGallery(
      env: env, l10n: l10n, progressStage: detailStage, errorStage: errorDetailStage, dir: dir)
    try renderAdapterCommandEditorGallery(env: env, l10n: l10n, stage: listStage, dir: dir)
  }

  private func renderDefaultAgentGallery(
    env: AdaptersGalleryEnv, l10n: LocalizationStore, rootStage: NSSize, dir: URL
  ) throws {
    var global = SettingsLayer()
    global[SettingKeys.fontSize] = 14
    global[SettingKeys.defaultAgent] = "claude"
    global[SettingKeys.harnessDefaultAgent] = "claude"
    var override = SettingsLayer()
    override[SettingKeys.harnessDefaultAgent] = "codex"

    let rootPalette = makeAdaptersGalleryPalette(
      env: env, scope: .workspace, global: global, override: override)
    rootPalette.render.selected = rootPalette.rootRowIndex(for: .harnessDefaultAgent) ?? 0
    try writePNG(
      paletteSnapshot(rootPalette.render, canvas: rootStage).environment(\.localization, l10n),
      size: rootStage,
      name: "palette_settings_root_harness_default_agent.png", dir: dir)

    let subPalette = makeAdaptersGalleryPalette(
      env: env, scope: .workspace, global: global, override: override)
    subPalette.drillIn(.harnessDefaultAgent)
    let subStage = NSSize(width: 500, height: 320)
    try writePNG(
      paletteSnapshot(subPalette.render, canvas: subStage).environment(\.localization, l10n),
      size: subStage,
      name: "palette_settings_harness_default_agent.png", dir: dir)

    var approvalGlobal = global
    approvalGlobal[SettingKeys.harnessApprovalPolicy] = .ask
    var approvalOverride = override
    approvalOverride[SettingKeys.harnessApprovalPolicy] = .never
    let approvalRoot = makeAdaptersGalleryPalette(
      env: env, scope: .workspace, global: approvalGlobal, override: approvalOverride)
    approvalRoot.render.selected = approvalRoot.rootRowIndex(for: .harnessApprovalPolicy) ?? 0
    try writePNG(
      paletteSnapshot(approvalRoot.render, canvas: rootStage).environment(\.localization, l10n),
      size: rootStage,
      name: "palette_settings_root_harness_approval_policy.png", dir: dir)

    let approvalSub = makeAdaptersGalleryPalette(
      env: env, scope: .workspace, global: approvalGlobal, override: approvalOverride)
    approvalSub.drillIn(.harnessApprovalPolicy)
    try writePNG(
      paletteSnapshot(approvalSub.render, canvas: subStage).environment(\.localization, l10n),
      size: subStage,
      name: "palette_settings_harness_approval_policy.png", dir: dir)
  }

  private func renderDefaultModelsGallery(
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
    func shot(_ p: SettingsPaletteModel, _ name: String) throws {
      try writePNG(
        paletteSnapshot(p.render, canvas: stage).environment(\.localization, l10n),
        size: stage, name: name, dir: dir)
    }

    let cachedPicker = makeAdaptersGalleryPalette(
      env: env, scope: .global, global: global, override: override, catalog: catalog)
    cachedPicker.drillIntoHarnessDefaultModels()
    cachedPicker.drillIntoHarnessDefaultModel(.claude)
    try shot(cachedPicker, "palette_settings_harness_default_model_picker.png")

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

  private func renderAdaptersListAndDetailGallery(
    env: AdaptersGalleryEnv, l10n: LocalizationStore, listStage: NSSize, detailStage: NSSize,
    dir: URL
  ) throws {
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] = "env CLAUDE_ACP=1 claude-agent-acp --stdio"
    var override = SettingsLayer()
    override[SettingKeys.harnessAdapterCommandClaude] = "~/bin/my-claude-acp --debug"

    let listPalette = makeAdaptersGalleryPalette(
      env: env, scope: .global, global: global, override: override)
    listPalette.openHarnessAdapters(focusing: nil)
    try writePNG(
      paletteSnapshot(listPalette.render, canvas: listStage).environment(\.localization, l10n),
      size: listStage,
      name: "palette_settings_harness_adapters_list.png", dir: dir)

    let detailPalette = makeAdaptersGalleryPalette(
      env: env, scope: .global, global: global, override: override)
    detailPalette.openHarnessAdapters(focusing: .codex)
    try writePNG(
      paletteSnapshot(detailPalette.render, canvas: detailStage).environment(\.localization, l10n),
      size: detailStage,
      name: "palette_settings_harness_adapter_detail_ready.png", dir: dir)
  }

  private func renderAdaptersProgressAndErrorGallery(
    env: AdaptersGalleryEnv, l10n: LocalizationStore, progressStage: NSSize, errorStage: NSSize,
    dir: URL
  ) throws {
    let snapshot = makeGalleryRegistrySnapshot()

    let progressCoord = makeGalleryCoordinator(adaptersDir: env.adaptersDir, pathDir: env.pathDir)
    progressCoord.applyPreviewState(
      registrySnapshot: snapshot,
      activeOperationKinds: [.claude],
      progressByKind: [
        .claude: HarnessAdapterProgress(
          kind: .claude, phase: .extracting(entriesProcessed: 18, totalEntries: nil))
      ])
    let progressPalette = makeAdaptersGalleryPalette(
      env: env, coordinatorOverride: progressCoord, scope: .global,
      global: SettingsLayer(), override: SettingsLayer())
    progressPalette.openHarnessAdapters(focusing: .claude)
    try writePNG(
      paletteSnapshot(progressPalette.render, canvas: progressStage)
        .environment(\.localization, l10n),
      size: progressStage,
      name: "palette_settings_harness_adapter_detail_progress_indeterminate.png", dir: dir)

    let errorAdaptersDir = env.adaptersDir.deletingLastPathComponent()
      .appendingPathComponent("adapters-binary-error", isDirectory: true)
    try FileManager.default.createDirectory(at: errorAdaptersDir, withIntermediateDirectories: true)
    _ = try HarnessAdapterTestSupport.seedManagedBinary(
      in: errorAdaptersDir, seed: .init(kind: .codex, version: "0.115.0"))
    let errorResolver = HarnessAdapterResolver(
      adaptersFolder: { errorAdaptersDir }, pathProvider: { env.pathDir.path })
    let errorCoord = makeGalleryCoordinator(adaptersDir: errorAdaptersDir, pathDir: env.pathDir)
    errorCoord.applyPreviewState(
      registrySnapshot: snapshot,
      errorByKind: [.codex: .networkError("connection timed out")])
    let errorPalette = makeAdaptersGalleryPalette(
      env: env, resolverOverride: errorResolver, coordinatorOverride: errorCoord, scope: .global,
      global: SettingsLayer(), override: SettingsLayer())
    errorPalette.openHarnessAdapters(focusing: .codex)
    try writePNG(
      paletteSnapshot(errorPalette.render, canvas: errorStage).environment(\.localization, l10n),
      size: errorStage,
      name: "palette_settings_harness_adapter_detail_error.png", dir: dir)
  }

  private func renderAdapterCommandEditorGallery(
    env: AdaptersGalleryEnv, l10n: LocalizationStore, stage: NSSize, dir: URL
  ) throws {
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandCodex] = "codex-acp --stdio"
    let editorPalette = makeAdaptersGalleryPalette(
      env: env, scope: .global, global: global, override: SettingsLayer())
    editorPalette.openHarnessAdapters(focusing: .codex)
    if let ctrl = editorPalette.activeSubpalette as? HarnessAdaptersSubpaletteController,
      let editIdx = ctrl.detailRows.firstIndex(of: .editCustomCommand)
    {
      editorPalette.render.selected = editIdx
      editorPalette.render.onActivate()
      ctrl.commandEditor?.selectScope(.workspace)
      ctrl.commandEditor?.currentDraft = "codex-acp --profile \"work"
    }
    try writePNG(
      paletteSnapshot(editorPalette.render, canvas: stage).environment(\.localization, l10n),
      size: stage,
      name: "palette_settings_harness_adapter_command_editor.png", dir: dir)
  }

  private func makeAdaptersGalleryEnv() throws -> AdaptersGalleryEnv {
    let root = TestScratch.caseDir.appendingPathComponent(
      "adapters-gallery-\(UUID().uuidString)", isDirectory: true)
    let adaptersDir = root.appendingPathComponent("adapters", isDirectory: true)
    let pathDir = root.appendingPathComponent("bin", isDirectory: true)
    let repoDir = root.appendingPathComponent("orbe-repo", isDirectory: true)
    let dbDir = root.appendingPathComponent("db", isDirectory: true)
    let fm = FileManager.default
    try fm.createDirectory(at: adaptersDir, withIntermediateDirectories: true)
    try fm.createDirectory(at: pathDir, withIntermediateDirectories: true)
    try fm.createDirectory(
      at: repoDir.appendingPathComponent(".git", isDirectory: true),
      withIntermediateDirectories: true)
    try fm.createDirectory(at: dbDir, withIntermediateDirectories: true)

    _ = try HarnessAdapterTestSupport.makeExecutable(in: pathDir, name: "node")
    _ = try HarnessAdapterTestSupport.makeExecutable(in: pathDir, name: "npm")
    _ = try HarnessAdapterTestSupport.makeExecutable(in: pathDir, name: "agy")
    _ = try HarnessAdapterTestSupport.seedManagedNPX(
      in: adaptersDir,
      seed: .init(kind: .codex, version: "0.115.0", packageName: "@openai/codex-acp"))

    let configStore = HarnessConfigStore.open(folder: dbDir)
    let repoTarget = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: repoDir.path))
    let resolver = HarnessAdapterResolver(
      adaptersFolder: { adaptersDir }, pathProvider: { pathDir.path })
    let coordinator = makeGalleryCoordinator(adaptersDir: adaptersDir, pathDir: pathDir)
    coordinator.applyPreviewState(registrySnapshot: makeGalleryRegistrySnapshot())

    return AdaptersGalleryEnv(
      adaptersDir: adaptersDir, pathDir: pathDir, configStore: configStore,
      resolver: resolver, coordinator: coordinator, repoDir: repoDir, repoTarget: repoTarget)
  }

  private func makeGalleryCoordinator(
    adaptersDir: URL, pathDir: URL
  ) -> HarnessAdapterCoordinator {
    let manager = HarnessAdapterTestSupport.makeTestAdapterManager(
      adaptersFolder: { adaptersDir }, pathProvider: { pathDir.path })
    return HarnessAdapterCoordinator(manager: manager)
  }

  private func makeGalleryRegistrySnapshot() -> HarnessRegistrySnapshot {
    let sha = String(repeating: "a", count: 64)
    let claude = HarnessRegistryEntry(
      kind: .claude, id: "claude-acp", name: "Claude ACP",
      version: HarnessSemVer(major: 0, minor: 22, patch: 1),
      description: nil, license: nil,
      repositoryURL: URL(string: "https://github.com/zed-industries/claude-agent-acp"),
      websiteURL: URL(string: "https://agentclientprotocol.com/adapters/claude"),
      licenseURL: nil,
      distribution: .binary(
        .init(
          platform: HarnessAdapterPersistence.supportedPlatform,
          archiveURL: URL(string: "https://cdn.example.com/claude-acp-0.22.1.tar.gz")!,
          sha256: sha, cmd: "bin/claude-agent-acp", args: [], env: [:])))
    let codex = HarnessRegistryEntry(
      kind: .codex, id: "codex-acp", name: "Codex ACP",
      version: HarnessSemVer(major: 0, minor: 116, patch: 0),
      description: nil, license: nil,
      repositoryURL: URL(string: "https://github.com/openai/codex-acp"),
      websiteURL: URL(string: "https://agentclientprotocol.com/adapters/codex"),
      licenseURL: nil,
      distribution: .npx(
        .init(
          packageName: "@openai/codex-acp",
          version: HarnessSemVer(major: 0, minor: 116, patch: 0), args: [], env: [:])))
    let agy = HarnessRegistryEntry(
      kind: .agy, id: "antigravity-acp", name: "Antigravity ACP",
      version: HarnessSemVer(major: 1, minor: 4, patch: 0),
      description: nil, license: nil,
      repositoryURL: nil,
      websiteURL: URL(string: "https://agentclientprotocol.com/adapters/antigravity"),
      licenseURL: nil,
      distribution: .binary(
        .init(
          platform: HarnessAdapterPersistence.supportedPlatform,
          archiveURL: URL(string: "https://cdn.example.com/antigravity-acp-1.4.0.zip")!,
          sha256: sha, cmd: "bin/agy-acp", args: [], env: [:])))
    return HarnessRegistrySnapshot(
      schemaVersion: "1",
      fetchedAt: Date().addingTimeInterval(-120),
      entries: [.claude: .success(claude), .codex: .success(codex), .agy: .success(agy)])
  }

  private func makeAdaptersGalleryPalette(
    env: AdaptersGalleryEnv,
    resolverOverride: HarnessAdapterResolver? = nil,
    coordinatorOverride: HarnessAdapterCoordinator? = nil,
    scope: SettingsScope,
    global: SettingsLayer,
    override: SettingsLayer,
    catalog: ((EffectiveSettings) -> HarnessModelCatalogSnapshot)? = nil
  ) -> SettingsPaletteModel {
    let context = HarnessSettingsContext(
      configStore: env.configStore, workspaceId: UUID(), workspaceName: "orbe-dev",
      workspaceRootPath: env.repoDir.path, tabCwd: env.repoDir.path,
      repositoryTarget: env.repoTarget,
      adapterResolver: resolverOverride ?? env.resolver,
      adapterCoordinator: coordinatorOverride ?? env.coordinator)
    return SettingsPaletteModel(
      values: ScopedSettingsValues(scope: scope, global: global, override: override),
      fontNames: ["Menlo", "Monaco"], agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: .ja), harnessContext: context,
      harnessModelCatalog: catalog)
  }
}
