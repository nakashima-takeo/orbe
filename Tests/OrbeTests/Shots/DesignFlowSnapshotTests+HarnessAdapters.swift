import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// `harness-default-agent` と ACP アダプタ管理（未導入→詳細遷移→Registry 確認→導入→カスタムコマンド編集）の flow。
extension DesignFlowSnapshotTests {
  func testSettingsPaletteHarnessDefaultAgent() throws {
    var global = SettingsLayer()
    global[SettingKeys.fontSize] = 14
    global[SettingKeys.defaultAgent] = "claude"
    let settings = SettingsPaletteModel(
      values: ScopedSettingsValues(scope: .global, global: global),
      fontNames: ["Menlo"], agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: .ja))
    let stage = NSSize(width: 500, height: 500)
    let rowIdx = try XCTUnwrap(settings.rootRowIndex(for: .harnessDefaultAgent))

    try flow(
      "settings_palette_harness_default_agent", size: stage,
      render: {
        paletteSnapshot(settings.render, canvas: stage)
          .environment(\.localization, LocalizationStore(language: .ja))
      },
      steps: [
        ("root", { settings.render.selected = rowIdx }),
        ("subpalette", { settings.render.onActivate() }),
        (
          "set_global_codex",
          {
            settings.render.selected = 2
            settings.render.onActivate()
          }
        ),
        (
          "workspace_inherited",
          {
            settings.render.selected = 0
            settings.render.onActivate()
            settings.render.selected = rowIdx
          }
        ),
        (
          "workspace_override_agy",
          {
            settings.render.onActivate()
            settings.render.selected = 3
            settings.render.onActivate()
          }
        ),
        ("workspace_reset", { settings.render.onDelete() }),
      ])
  }

  func testSettingsPaletteHarnessApprovalPolicy() throws {
    var global = SettingsLayer()
    global[SettingKeys.fontSize] = 14
    global[SettingKeys.defaultAgent] = "claude"
    let settings = SettingsPaletteModel(
      values: ScopedSettingsValues(scope: .global, global: global),
      fontNames: ["Menlo"], agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: .ja))
    let stage = NSSize(width: 500, height: 500)
    let rowIdx = try XCTUnwrap(settings.rootRowIndex(for: .harnessApprovalPolicy))

    try flow(
      "settings_palette_harness_approval_policy", size: stage,
      render: {
        paletteSnapshot(settings.render, canvas: stage)
          .environment(\.localization, LocalizationStore(language: .ja))
      },
      steps: [
        ("root", { settings.render.selected = rowIdx }),
        ("subpalette", { settings.render.onActivate() }),
        (
          "set_global_ask",
          {
            settings.render.selected = 0
            settings.render.onActivate()
          }
        ),
        (
          "workspace_inherited",
          {
            settings.render.selected = 0
            settings.render.onActivate()
            settings.render.selected = rowIdx
          }
        ),
        (
          "workspace_override_never",
          {
            settings.render.onActivate()
            settings.render.selected = 2
            settings.render.onActivate()
          }
        ),
        ("workspace_reset", { settings.render.onDelete() }),
      ])
  }

  func testSettingsPaletteHarnessAdapters() throws {
    let env = try makeAdaptersFlowEnv()
    defer { env.configStore.close() }

    let stage = NSSize(width: 540, height: 620)
    let emptyModel = makeAdapterMissingStreamModel(cwd: env.repoDir.path)
    var showingEmptyState = true

    try flow(
      "settings_palette_harness_adapters", size: stage,
      render: {
        Group {
          if showingEmptyState {
            HarnessTabScreenView(model: emptyModel, dock: { EmptyView() }, footer: { EmptyView() })
              .frame(width: stage.width, height: stage.height)
              .background(Color.theme.bgBase)
          } else {
            paletteSnapshot(env.palette.render, canvas: stage)
          }
        }
        .environment(\.localization, LocalizationStore(language: .ja))
      },
      steps: makeAdaptersFlowSteps(env: env, onLeaveEmpty: { showingEmptyState = false }))
  }

  private struct AdaptersFlowEnv {
    let repoDir: URL
    let configStore: HarnessConfigStore
    let coordinator: HarnessAdapterCoordinator
    let palette: SettingsPaletteModel
  }

  private func makeAdapterMissingStreamModel(cwd: String) -> HarnessStreamModel {
    HarnessStreamModel(
      body: HarnessTabBody(
        conversationId: UUID(), cwd: cwd, hostView: HarnessTabHostView(),
        binding: .fresh(failure: .adapterNotInstalled(.claude))),
      actions: HarnessStreamActions(
        onRetryConnect: {}, onOpenAdapterSettings: { _ in },
        onOpenModelPalette: {}, onOpenSessionsPalette: {},
        loadInputHistory: { _ in [] }, loadTrustedSkills: { _ in [] },
        onStreamStateChanged: {}))
  }

  private func makeAdaptersFlowSteps(
    env: AdaptersFlowEnv, onLeaveEmpty: @escaping () -> Void
  ) -> [(label: String, action: () -> Void)] {
    [
      ("empty_state", {}),
      (
        "direct_detail",
        {
          onLeaveEmpty()
          env.palette.openHarnessAdapters(focusing: .claude)
        }
      ),
      (
        "registry_checked",
        {
          env.palette.render.onActivate()
          pumpMain(
            until: {
              !env.coordinator.isFetchingRegistry && env.coordinator.registrySnapshot != nil
            },
            timeout: 5, "公式 Registry 取得完了")
        }
      ),
      (
        "install_indeterminate",
        {
          env.coordinator.applyPreviewState(
            registrySnapshot: env.coordinator.registrySnapshot,
            activeOperationKinds: [.claude],
            progressByKind: [
              .claude: HarnessAdapterProgress(
                kind: .claude, phase: .extracting(entriesProcessed: 18, totalEntries: nil))
            ])
        }
      ),
      (
        "install_completed",
        {
          env.coordinator.applyPreviewState(registrySnapshot: env.coordinator.registrySnapshot)
          env.coordinator.install(kind: .claude)
          pumpMain(
            until: { !env.coordinator.isOperationActive(for: .claude) },
            timeout: 5, "claude アダプタ導入完了")
        }
      ),
      ("custom_cmd_error", { self.enterCustomCommandWithError(env.palette) }),
      ("custom_cmd_saved", { self.saveValidCustomCommand(env.palette) }),
      ("custom_cmd_reset", { self.resetCustomCommand(env.palette) }),
    ]
  }

  private func enterCustomCommandWithError(_ palette: SettingsPaletteModel) {
    guard let ctrl = palette.activeSubpalette as? HarnessAdaptersSubpaletteController,
      let editIdx = ctrl.detailRows.firstIndex(of: .editCustomCommand)
    else { return }
    palette.render.selected = editIdx
    palette.render.onActivate()
    ctrl.commandEditor?.currentDraft = "claude-agent-acp --bad \"unclosed"
    ctrl.commandEditor?.confirm()
  }

  private func saveValidCustomCommand(_ palette: SettingsPaletteModel) {
    guard let ctrl = palette.activeSubpalette as? HarnessAdaptersSubpaletteController else {
      return
    }
    ctrl.commandEditor?.currentDraft = "claude-agent-acp --stdio"
    ctrl.commandEditor?.confirm()
  }

  private func resetCustomCommand(_ palette: SettingsPaletteModel) {
    guard let ctrl = palette.activeSubpalette as? HarnessAdaptersSubpaletteController else {
      return
    }
    ctrl.commandEditor?.reset()
  }

  private func makeAdaptersFlowEnv() throws -> AdaptersFlowEnv {
    let root = TestScratch.caseDir.appendingPathComponent(
      "flow-adapters-\(UUID().uuidString)", isDirectory: true)
    let adaptersDir = root.appendingPathComponent("adapters", isDirectory: true)
    let pathDir = root.appendingPathComponent("empty-path", isDirectory: true)
    let repoDir = root.appendingPathComponent("orbe-repo", isDirectory: true)
    let dbDir = root.appendingPathComponent("db", isDirectory: true)
    let fm = FileManager.default
    try fm.createDirectory(at: adaptersDir, withIntermediateDirectories: true)
    try fm.createDirectory(at: pathDir, withIntermediateDirectories: true)
    try fm.createDirectory(
      at: repoDir.appendingPathComponent(".git", isDirectory: true),
      withIntermediateDirectories: true)
    try fm.createDirectory(at: dbDir, withIntermediateDirectories: true)

    let transport = makeClaudeInstallTransport()
    let manager = HarnessAdapterTestSupport.makeTestAdapterManager(
      adaptersFolder: { adaptersDir }, transport: transport, pathProvider: { pathDir.path })
    let coordinator = HarnessAdapterCoordinator(manager: manager)
    let resolver = HarnessAdapterResolver(
      adaptersFolder: { adaptersDir }, pathProvider: { pathDir.path })
    let configStore = HarnessConfigStore.open(folder: dbDir)
    let repoTarget = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: repoDir.path))
    let context = HarnessSettingsContext(
      configStore: configStore, workspaceId: UUID(), workspaceName: "orbe-dev",
      workspaceRootPath: repoDir.path, tabCwd: repoDir.path, repositoryTarget: repoTarget,
      adapterResolver: resolver, adapterCoordinator: coordinator)
    let palette = SettingsPaletteModel(
      values: ScopedSettingsValues(scope: .global, global: SettingsLayer()),
      fontNames: ["Menlo"], agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: .ja), harnessContext: context)
    return AdaptersFlowEnv(
      repoDir: repoDir, configStore: configStore, coordinator: coordinator, palette: palette)
  }

  private func makeClaudeInstallTransport() -> StubHarnessAdapterHTTPTransport {
    let archive = HarnessAdapterTarGzBuilder.buildTarGz([
      HarnessAdapterTarGzBuilder.file(
        "bin/claude-agent-acp", content: Data("#!/bin/sh\nexit 0\n".utf8), mode: 0o755)
    ])
    let sha = HarnessAdapterTestSupport.sha256Hex(archive)
    let registryJSON = """
      {
        "version": "1",
        "agents": [
          {
            "id": "claude-acp",
            "name": "Claude ACP",
            "version": "0.22.1",
            "website": "https://agentclientprotocol.com/adapters/claude",
            "distribution": {
              "binary": {
                "darwin-aarch64": {
                  "archive": "https://cdn.example.com/claude-acp.tar.gz",
                  "sha256": "\(sha)",
                  "cmd": "bin/claude-agent-acp"
                }
              }
            }
          }
        ]
      }
      """
    return StubHarnessAdapterHTTPTransport(
      fetch: { _, _ in Data(registryJSON.utf8) },
      download: { _, destination, _, onProgress in
        try archive.write(to: destination)
        onProgress(.init(bytesReceived: Int64(archive.count), totalBytes: Int64(archive.count)))
        return Int64(archive.count)
      })
  }
}
