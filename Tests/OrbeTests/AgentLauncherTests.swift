import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

final class AgentLauncherTests: OrbeTestCase {
  var bundled: URL!
  var runs: URL!

  override func setUpWithError() throws {
    bundled = try XCTUnwrap(BundledResources.root).appendingPathComponent("agent-plugin")
    runs = TestScratch.caseDir.appendingPathComponent("install-runs.log")
    try installStubScript()
    try write("plugins/orbe-agent-dev/mcp_config.json", "{}")
    try write("codex/orbe-agent-dev/.codex-plugin/plugin.json", "{}")
    AppStatePersistence.save(AppStateFile(agentPluginsInstalled: true))
  }

  func makeController(_ state: AppStateFile = AppStateFile()) throws -> WindowController {
    var state = state
    state.preferredLanguage = "ja"
    AppStatePersistence.save(state)
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(name: "main", rootPath: TestScratch.caseDir.path, activeTab: 0, tabs: [])
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    return WindowController(window: OrbeWindowFake(), terminals: TabTerminalsFake())
  }

  func write(_ rel: String, _ text: String) throws {
    let url = bundled.appendingPathComponent(rel)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
  }

  func installStubScript(_ body: String? = nil) throws {
    let defaultBody = """
      for cli in "$@"; do
        echo "start $cli"
        if command -v "$cli" >/dev/null 2>&1; then
          echo "installed $cli"
        else
          echo "skip-no-cli $cli"
        fi
      done
      """
    try write(
      "install.sh",
      """
      #!/bin/sh
      shift 5
      echo "$*" >> "\(runs.path)"
      \(body ?? defaultBody)
      """)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755], ofItemAtPath: bundled.appendingPathComponent("install.sh").path)
  }

  var registeredDigests: [String: String]? {
    AppStatePersistence.load()?.registeredAgentPluginDigests
  }

  var invocations: [[String]] {
    ((try? String(contentsOf: runs, encoding: .utf8)) ?? "")
      .split(separator: "\n")
      .map { $0.split(separator: " ").map(String.init) }
  }

  private var registeredDigest: String? {
    registeredDigests?["claude"]
  }

  private var runCount: Int {
    invocations.count
  }

  func testInstallerRunsOnlyOnLaunchesWhosePackageContentsChanged() throws {
    _ = try stageFakeAgent("claude")
    let launcher = AgentLauncher()
    launcher.registersPlugin = true

    launcher.syncAgentPluginOnLaunch()
    XCTAssertTrue(
      FileManager.default.fileExists(
        atPath: try XCTUnwrap(AgentPluginInstaller.stablePluginDir).path),
      "登録する起動は、呼び出しの中で実体化する。"
        + "これが待たずに成り立たなくなれば、testIsolatedLauncherNeitherMaterializesNorRegisters の確かめる時点も成り立たない")
    pumpMain(until: { registeredDigest != nil }, "登録の記録が無い起動で入れ直す")
    let first = registeredDigest

    launcher.syncAgentPluginOnLaunch()

    try write("plugins/orbe-agent-dev/mcp_config.json", #"{"mcpServers":{}}"#)
    launcher.syncAgentPluginOnLaunch()
    pumpMain(until: { registeredDigest != first }, "中身の変わった起動で入れ直す")

    XCTAssertEqual(runCount, 2, "同じ中身の起動では走らない")
  }

  func testIsolatedLauncherNeitherMaterializesNorRegisters() throws {
    _ = try stageFakeAgent("claude")
    let launcher = AgentLauncher()
    XCTAssertFalse(launcher.registersPlugin, "ORBE_STATE_DIR を持つ Orbe は既定で登録しない")

    launcher.syncAgentPluginOnLaunch()

    let place = try XCTUnwrap(AgentPluginInstaller.stablePluginDir)
    XCTAssertFalse(FileManager.default.fileExists(atPath: place.path), "実体化しない")
    XCTAssertTrue(
      holds(for: 1) { runCount == 0 }, "中身の指紋が記録と違っても登録しない（install.sh が走った）")
    XCTAssertNil(registeredDigest)

    let wc = try makeController()
    XCTAssertEqual(wc.presentedOverlay, .none, "登録のためのオンボーディングを出さない")
    XCTAssertNil(wc.model.onboarding)
  }

  func testInitialCLIDetectionPendingBlocksImplicitHarnessUntilExplicitOrResolved() throws {
    XCTAssertTrue(
      AgentLauncher.isInitialCLIDetectionPending(
        hasResolvedCatalog: false, hasCLI: false, configuredDefault: nil))
    XCTAssertFalse(
      AgentLauncher.isInitialCLIDetectionPending(
        hasResolvedCatalog: false, hasCLI: false, configuredDefault: "harness"))
    XCTAssertFalse(
      AgentLauncher.isInitialCLIDetectionPending(
        hasResolvedCatalog: false, hasCLI: true, configuredDefault: nil))
    XCTAssertFalse(
      AgentLauncher.isInitialCLIDetectionPending(
        hasResolvedCatalog: true, hasCLI: false, configuredDefault: nil))

    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let previousPATH = ShellPATH.shared
    ShellPATH.shared = ShellPATH(probe: {
      entered.signal()
      _ = release.wait(timeout: .now() + 10)
      return "/usr/bin:/bin"
    })
    defer {
      release.signal()
      ShellPATH.shared = previousPATH
    }

    let wc = try makeController()
    XCTAssertEqual(entered.wait(timeout: .now() + 5), .success, "前提: 初回検出 probe に到達")
    XCTAssertFalse(wc.agentLauncher.hasResolvedCatalog, "前提: 初回検出未完了")

    wc.launchDefaultAgent()
    XCTAssertTrue(wc.current.tabs.isEmpty, "初回検出待ち中は harness を自動起動しない")
    XCTAssertEqual(wc.presentedOverlay, .agentPalette)
    XCTAssertEqual(wc.model.agentPalette?.render.rows.map(\.enabled), [false])
    wc.dismissPalette()

    wc.applySetting(SettingChange(SettingKeys.defaultAgent, "harness"), scope: .global)
    wc.launchDefaultAgent()
    XCTAssertEqual(wc.current.tabs.map { $0.harnessBody != nil }, [true])

    release.signal()
    pumpMain(
      until: {
        wc.agentLauncher.hasResolvedCatalog
          && AppStatePersistence.load()?.cachedShellPath == "/usr/bin:/bin"
      },
      "初回検出完了とキャッシュ反映")
    wc.applySetting(SettingChange(SettingKeys.defaultAgent, nil), scope: .global)
    wc.launchDefaultAgent()
    XCTAssertEqual(wc.current.tabs.map { $0.harnessBody != nil }, [true, true])
  }
}

extension AgentLauncherTests {
  func testResolveGUIStateCoversPendingCustomExplicitHarnessAndFallback() {
    let empty = EffectiveSettings(SettingsLayer())
    let pending = AgentLauncher.resolveGUIState(
      detected: [], settings: empty, hasResolvedCatalog: false)
    XCTAssertEqual(pending.options, [.harness])
    XCTAssertNil(pending.defaultOption)
    XCTAssertTrue(pending.isDetecting, "初回未解決・外部 CLI 空・未設定は検出待ち")

    var customLayer = SettingsLayer()
    customLayer[SettingKeys.agentCommandCodex] = "mise exec -- codex --no-daemon"
    let customCodex = AgentLaunchOption.cli(
      ResolvedAgent(
        command: "codex",
        source: .custom(command: "mise exec -- codex --no-daemon", detectedPath: nil)))
    let withCustom = AgentLauncher.resolveGUIState(
      detected: [], settings: EffectiveSettings(customLayer), hasResolvedCatalog: false)
    XCTAssertEqual(withCustom.options, [customCodex, .harness])
    XCTAssertEqual(withCustom.defaultOption, customCodex)
    XCTAssertFalse(withCustom.isDetecting, "初回未解決でもカスタム外部 CLI があれば即確定")

    var harnessLayer = SettingsLayer()
    harnessLayer[SettingKeys.defaultAgent] = AgentLaunchOption.harnessCommand
    let explicitHarness = AgentLauncher.resolveGUIState(
      detected: [], settings: EffectiveSettings(harnessLayer), hasResolvedCatalog: false)
    XCTAssertEqual(explicitHarness.options, [.harness])
    XCTAssertEqual(explicitHarness.defaultOption, .harness)
    XCTAssertFalse(explicitHarness.isDetecting, "harness 明示は初回検出完了を待たずに確定")

    let resolvedEmpty = AgentLauncher.resolveGUIState(
      detected: [], settings: empty, hasResolvedCatalog: true)
    XCTAssertEqual(resolvedEmpty.options, [.harness])
    XCTAssertEqual(resolvedEmpty.defaultOption, .harness)
    XCTAssertFalse(resolvedEmpty.isDetecting, "検出完了後は外部 CLI 空でも harness へ解決")

    let claudeCLI = AgentCLI(command: "claude", path: "/usr/local/bin/claude")
    let agyCLI = AgentCLI(command: "agy", path: "/usr/local/bin/agy")
    var configured = customLayer
    configured[SettingKeys.defaultAgent] = "codex"
    let mixed = AgentLauncher.resolveGUIState(
      detected: [agyCLI, claudeCLI], settings: EffectiveSettings(configured),
      hasResolvedCatalog: true)
    XCTAssertEqual(mixed.options.map(\.command), ["claude", "codex", "agy", "harness"])
    XCTAssertEqual(mixed.defaultOption, customCodex, "有効な default-agent 指定を優先")
    XCTAssertFalse(mixed.isDetecting)

    configured[SettingKeys.defaultAgent] = "missing"
    let fallback = AgentLauncher.resolveGUIState(
      detected: [agyCLI, claudeCLI], settings: EffectiveSettings(configured),
      hasResolvedCatalog: true)
    XCTAssertEqual(
      fallback.defaultOption,
      .cli(ResolvedAgent(command: "claude", source: .detected(path: "/usr/local/bin/claude"))),
      "無効な設定値は利用可能集合の先頭へフォールバック")
  }

  func testShowPaletteReflectsCustomAndExplicitHarnessDuringPendingAndReloadsOnResolve() throws {
    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let previousPATH = ShellPATH.shared
    ShellPATH.shared = ShellPATH(probe: {
      entered.signal()
      _ = release.wait(timeout: .now() + 10)
      return "/usr/bin:/bin"
    })
    defer {
      release.signal()
      ShellPATH.shared = previousPATH
    }

    let wc = try makeController()
    XCTAssertEqual(entered.wait(timeout: .now() + 5), .success, "前提: 初回検出 probe に到達")
    nextTurn()
    XCTAssertFalse(wc.agentLauncher.hasResolvedCatalog, "前提: ターン経過後も初回検出未完了")

    wc.applySetting(
      SettingChange(SettingKeys.agentCommandClaude, "FOO=1 claude"), scope: .global)
    wc.showAgentPalette()
    let customPalette = try XCTUnwrap(wc.model.agentPalette)
    XCTAssertFalse(customPalette.isDetecting)
    XCTAssertEqual(customPalette.render.rows.map(\.enabled), [true, true])
    XCTAssertEqual(customPalette.render.rows.map(\.label), ["● claude", "  harness"])
    customPalette.goBack()

    wc.applySetting(SettingChange(SettingKeys.agentCommandClaude, nil), scope: .global)
    wc.applySetting(
      SettingChange(SettingKeys.defaultAgent, AgentLaunchOption.harnessCommand), scope: .global)
    wc.showAgentPalette()
    let explicitPalette = try XCTUnwrap(wc.model.agentPalette)
    XCTAssertFalse(explicitPalette.isDetecting)
    XCTAssertEqual(explicitPalette.render.rows.map(\.enabled), [true])
    XCTAssertEqual(explicitPalette.render.rows.map(\.label), ["● harness"])
    explicitPalette.goBack()

    wc.applySetting(SettingChange(SettingKeys.defaultAgent, nil), scope: .global)
    wc.showAgentPalette()
    let pendingPalette = try XCTUnwrap(wc.model.agentPalette)
    XCTAssertTrue(pendingPalette.isDetecting)
    XCTAssertEqual(pendingPalette.render.rows.map(\.enabled), [false])

    release.signal()
    pumpMain(
      until: {
        wc.agentLauncher.hasResolvedCatalog
          && AppStatePersistence.load()?.cachedShellPath == "/usr/bin:/bin"
      },
      "初回検出完了とキャッシュ反映")
    XCTAssertFalse(pendingPalette.isDetecting, "検出が終わると、開いているパレットの検出中表示が解ける")
    XCTAssertEqual(pendingPalette.render.rows.map(\.enabled), [true])
    XCTAssertEqual(pendingPalette.render.rows.map(\.label), ["● harness"])
  }
}
