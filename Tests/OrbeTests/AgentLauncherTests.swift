import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 起動時のプラグイン同期——導入済みの利用者には、同梱プラグインの中身が変わった起動でだけ
/// `install.sh` が裏で走る。
///
/// 壊れると何が起きるか: 中身が変わっても codex / agy が古いコピー（MCP 定義の無い版など）を読み続ける。
/// 逆に、変わっていない起動でも毎回入れ直し、そのたびに agy からプラグインが一瞬外れる。
final class AgentLauncherTests: OrbeTestCase {
  private var bundled: URL!  // 同梱プラグイン（`.app` の Resources/agent-plugin に当たる）
  private var runs: URL!  // fake install.sh が起こされるたびに 1 行足す

  override func setUpWithError() throws {
    bundled = try XCTUnwrap(BundledResources.root).appendingPathComponent("agent-plugin")
    runs = TestScratch.caseDir.appendingPathComponent("install-runs.log")
    try write(
      "install.sh",
      """
      #!/bin/sh
      echo run >> "\(runs.path)"
      echo "start claude"
      echo "installed claude"
      """)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755], ofItemAtPath: bundled.appendingPathComponent("install.sh").path)
    try write("plugins/orbe-agent-dev/mcp_config.json", "{}")
    try write("codex/orbe-agent-dev/.codex-plugin/plugin.json", "{}")
    AppStatePersistence.save(AppStateFile(agentPluginsInstalled: true))
  }

  private func write(_ rel: String, _ text: String) throws {
    let url = bundled.appendingPathComponent(rel)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
  }

  private var registeredDigest: String? { AppStatePersistence.load()?.registeredAgentPluginDigest }

  private var runCount: Int {
    ((try? String(contentsOf: runs, encoding: .utf8)) ?? "").split(separator: "\n").count
  }

  func testInstallerRunsOnlyOnLaunchesWhosePackageContentsChanged() throws {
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

    launcher.syncAgentPluginOnLaunch()  // 同じ中身のまま起動し直す

    try write("plugins/orbe-agent-dev/mcp_config.json", #"{"mcpServers":{}}"#)
    launcher.syncAgentPluginOnLaunch()
    pumpMain(until: { registeredDigest != first }, "中身の変わった起動で入れ直す")

    XCTAssertEqual(runCount, 2, "同じ中身の起動では走らない")
  }

  /// 隔離起動（`ORBE_STATE_DIR` を持つ Orbe）は既定で、実体化も CLI への登録（install.sh）も、そのための
  /// オンボーディングもしない。
  ///
  /// 壊れると何が起きるか: 検証用に起こした Orbe が利用者の claude / codex / agy の登録先を自分の一時フォルダへ向け替え、
  /// codex / agy のコピーを検証中の中身で上書きする。片付けた後には利用者の agent から状態追跡と MCP が消える。
  ///
  /// 実体化しないことは、呼び出しの直後に確かめる（実体化は呼び出しの中で同期に済む）。登録しないことは、1 秒のあいだ
  /// 見張って確かめる。登録は `install.sh` の子プロセスで走り、起動したかをテストから確認する手段が無い（導入中のプロセスは
  /// `AgentLauncher` の private な状態）。本番に、登録が始まるまでの遅延の定数は無い。1 秒は、登録する起動で偽の
  /// `install.sh` が起動から記録を書くまでの時間（手元で約 0.01 秒）より十分に長くとった。
  func testIsolatedLauncherNeitherMaterializesNorRegisters() throws {
    let launcher = AgentLauncher()
    XCTAssertFalse(launcher.registersPlugin, "ORBE_STATE_DIR を持つ Orbe は既定で登録しない")

    launcher.syncAgentPluginOnLaunch()

    let place = try XCTUnwrap(AgentPluginInstaller.stablePluginDir)
    XCTAssertFalse(FileManager.default.fileExists(atPath: place.path), "実体化しない")
    XCTAssertTrue(
      holds(for: 1) { runCount == 0 }, "中身の指紋が記録と違っても登録しない（install.sh が走った）")
    XCTAssertNil(registeredDigest)

    AppStatePersistence.save(AppStateFile())
    let model = AppShellModel(statusModel: StatusRowModel(), content: NSView())
    launcher.appModel = model
    launcher.showOnboardingIfNeeded()
    XCTAssertEqual(model.overlay, .none, "登録のためのオンボーディングを出さない")
    XCTAssertNil(model.onboarding)
  }

  /// `resumeSpawn` はカスタム起動コマンド指定時に PATH 未検出でも `/bin/sh -c --` 形式で再開コマンドを組み、
  /// 未指定かつ PATH 未検出なら nil（素のシェルへフォールバック）を返す。
  func testResumeSpawnUsesCustomCommandEvenWhenNotOnPath() throws {
    let launcher = AgentLauncher()
    let session = AgentSession(command: "claude", sessionId: "sess-1")

    XCTAssertNil(
      launcher.resumeSpawn(for: session, customCommand: nil),
      "PATH 未検出かつカスタム未設定は再開不能で nil")

    let spawned = try XCTUnwrap(
      launcher.resumeSpawn(
        for: session, customCommand: "ENV=1 my-claude", firstInput: "続き"))
    XCTAssertTrue(spawned.command.hasPrefix("/bin/sh -c -- "), spawned.command)
    XCTAssertTrue(spawned.command.contains("ENV=1 my-claude \"$@\""), spawned.command)
    XCTAssertTrue(spawned.command.contains("--resume sess-1 -- '続き'"), spawned.command)
  }

  /// `launchDefault` は注入された `effectiveSettings`（カスタム設定のみの未検出エージェントと
  /// `default-agent`）から解決した `ResolvedAgent` を `onLaunch` へ渡す。
  func testLaunchDefaultUsesAvailableAgentsProviderIncludingCustomOnlyAgent() {
    let launcher = AgentLauncher()
    var settings = SettingsLayer()
    settings[SettingKeys.agentCommandClaude] = "FOO=1 claude"
    settings[SettingKeys.agentCommandAgy] = "mise exec -- agy"
    settings[SettingKeys.defaultAgent] = "agy"
    launcher.effectiveSettings = { EffectiveSettings(settings) }
    let customAgy = AgentLaunchOption.cli(
      ResolvedAgent(command: "agy", source: .custom(command: "mise exec -- agy", detectedPath: nil))
    )
    let customClaude = AgentLaunchOption.cli(
      ResolvedAgent(command: "claude", source: .custom(command: "FOO=1 claude", detectedPath: nil)))

    var launched: AgentLaunchOption?
    launcher.onLaunch = { agent, _ in launched = agent }

    launcher.launchDefault()
    XCTAssertEqual(launched, customAgy, "設定値が利用可能集合にあればそれを起動")

    settings[SettingKeys.defaultAgent] = "codex"
    launcher.launchDefault()
    XCTAssertEqual(launched, customClaude, "設定値が利用不可なら利用可能集合の先頭へフォールバック")
  }

  /// 外部 CLI の初回検出完了前かつ外部 CLI 空の間は、`default-agent = "harness"` 明示時を除き
  /// `⌘⇧C` が `harness` を誤起動せず検出中パレットを開き、完了後に `harness` へ解決される。
  func testInitialCLIDetectionPendingBlocksImplicitHarnessUntilExplicitOrResolved() {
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

    let launcher = AgentLauncher()
    let model = AppShellModel(statusModel: StatusRowModel(), content: NSView())
    launcher.appModel = model
    var settings = SettingsLayer()
    launcher.effectiveSettings = { EffectiveSettings(settings) }
    var launched: [AgentLaunchOption] = []
    launcher.onLaunch = { option, _ in launched.append(option) }
    XCTAssertEqual(entered.wait(timeout: .now() + 5), .success, "前提: 初回検出 probe に到達")
    XCTAssertFalse(launcher.hasResolvedCatalog, "前提: 初回検出未完了")

    // 未設定のまま ⌘⇧C → harness を誤起動せず検出中パレットを開く。
    settings[SettingKeys.defaultAgent] = nil
    launcher.launchDefault()
    XCTAssertTrue(launched.isEmpty, "初回検出待ち中は harness を自動起動しない")
    XCTAssertEqual(model.overlay, .agentPalette)
    XCTAssertEqual(model.agentPalette?.render.rows.map(\.enabled), [false])

    // default-agent = "harness" 明示時は初回検出完了を待たずに起動できる。
    settings[SettingKeys.defaultAgent] = "harness"
    launcher.launchDefault()
    XCTAssertEqual(launched, [.harness])

    // 検出完了後は未設定でも harness へ解決して起動する。
    release.signal()
    pumpMain(
      until: {
        launcher.hasResolvedCatalog
          && AppStatePersistence.load()?.cachedShellPath == "/usr/bin:/bin"
      },
      "初回検出完了とキャッシュ反映")
    settings[SettingKeys.defaultAgent] = nil
    launcher.launchDefault()
    XCTAssertEqual(launched, [.harness, .harness])
  }
}

extension AgentLauncherTests {
  /// `resolveGUIState` が初回検出待ち・カスタム外部 CLI あり・`"harness"` 明示・
  /// 解決済み優先順（`claude > codex > agy > harness`）・無効設定フォールバックを一貫して解決する。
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

  /// 初回検出未完了でもカスタム外部 CLI あり／`"harness"` 明示なら `showPalette()` で即一覧表示され、
  /// 検出待ち表示のまま開いた起動パレットは `handleResolved()` で自動的に一覧へ差し替わる。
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

    let launcher = AgentLauncher()
    launcher.localization = LocalizationStore(language: .ja)
    let model = AppShellModel(statusModel: StatusRowModel(), content: NSView())
    launcher.appModel = model
    var settings = SettingsLayer()
    launcher.effectiveSettings = { EffectiveSettings(settings) }
    XCTAssertEqual(entered.wait(timeout: .now() + 5), .success, "前提: 初回検出 probe に到達")
    nextTurn()
    XCTAssertFalse(launcher.hasResolvedCatalog, "前提: ターン経過後も初回検出未完了")

    // 1. カスタム外部 CLI あり → 初回検出未完了でも即一覧表示。
    settings[SettingKeys.agentCommandClaude] = "FOO=1 claude"
    launcher.showPalette()
    let customPalette = try XCTUnwrap(model.agentPalette)
    XCTAssertFalse(customPalette.isDetecting)
    XCTAssertEqual(customPalette.render.rows.map(\.enabled), [true, true])
    XCTAssertEqual(customPalette.render.rows.map(\.label), ["● claude", "  harness"])
    customPalette.goBack()

    // 2. default-agent = "harness" 明示 → 初回検出未完了でも即一覧表示。
    settings = SettingsLayer()
    settings[SettingKeys.defaultAgent] = AgentLaunchOption.harnessCommand
    launcher.showPalette()
    let explicitPalette = try XCTUnwrap(model.agentPalette)
    XCTAssertFalse(explicitPalette.isDetecting)
    XCTAssertEqual(explicitPalette.render.rows.map(\.enabled), [true])
    XCTAssertEqual(explicitPalette.render.rows.map(\.label), ["● harness"])
    explicitPalette.goBack()

    // 3. 未設定・外部 CLI 空で検出待ちパレットを開いたまま検出完了 → 自動で一覧へ差し替わる。
    settings = SettingsLayer()
    launcher.showPalette()
    let pendingPalette = try XCTUnwrap(model.agentPalette)
    XCTAssertTrue(pendingPalette.isDetecting)
    XCTAssertEqual(pendingPalette.render.rows.map(\.enabled), [false])

    release.signal()
    pumpMain(
      until: {
        launcher.hasResolvedCatalog
          && AppStatePersistence.load()?.cachedShellPath == "/usr/bin:/bin"
      },
      "初回検出完了とキャッシュ反映")
    XCTAssertFalse(pendingPalette.isDetecting, "handleResolved で開中パレットの検出中表示が解ける")
    XCTAssertEqual(pendingPalette.render.rows.map(\.enabled), [true])
    XCTAssertEqual(pendingPalette.render.rows.map(\.label), ["● harness"])
  }
}
