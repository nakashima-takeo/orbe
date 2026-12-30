import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension AgentLauncherTests {
  private var fakeBinDir: URL {
    TestScratch.caseDir.appendingPathComponent("fake-bin", isDirectory: true)
  }

  private func addFakeCLI(_ command: String) throws {
    try FileManager.default.createDirectory(at: fakeBinDir, withIntermediateDirectories: true)
    let executable = fakeBinDir.appendingPathComponent(command)
    try "#!/bin/sh\nexit 0\n".write(to: executable, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
  }

  private func configureFakeBinPATH() {
    let dir = fakeBinDir.path
    ShellPATH.shared = ShellPATH(probe: { "\(dir):/usr/bin:/bin" })
  }

  private func currentPackageDigest() throws -> String {
    let dir = try XCTUnwrap(AgentPluginInstaller.materializeStablePlugin())
    return try XCTUnwrap(AgentPluginInstaller.digest(of: dir))
  }

  private func makeSyncingLauncher() -> AgentLauncher {
    let launcher = AgentLauncher()
    launcher.registersPlugin = true
    return launcher
  }

  private func makeSyncingController(
    _ state: AppStateFile = AppStateFile(preferredLanguage: "ja")
  ) throws -> WindowController {
    let wc = try makeController(state)
    wc.agentLauncher.registersPlugin = true
    wc.agentLauncher.syncAgentPluginOnLaunch()
    return wc
  }

  private func installGatedStubScript(for gatedCLI: String, started: URL, gate: URL) throws {
    try installStubScript(
      """
      for cli in "$@"; do
        echo "start $cli"
        if [ "$cli" = "\(gatedCLI)" ]; then
          : > "\(started.path)"
          end=$(( $(date +%s) + 30 ))
          while [ ! -e "\(gate.path)" ] && [ "$(date +%s)" -lt "$end" ]; do sleep 0.05; done
        fi
        if command -v "$cli" >/dev/null 2>&1; then
          echo "installed $cli"
        else
          echo "skip-no-cli $cli"
        fi
      done
      """)
  }

  func testLaunchSyncRegistersOnlyNewlyDetectedUnregisteredCLIs() throws {
    try addFakeCLI("claude")
    try addFakeCLI("codex")
    configureFakeBinPATH()
    let digest = try currentPackageDigest()
    AppStatePersistence.save(
      AppStateFile(agentPluginsInstalled: true, registeredAgentPluginDigests: ["claude": digest]))

    let launcher = makeSyncingLauncher()
    launcher.syncAgentPluginOnLaunch()

    pumpMain(until: { self.registeredDigests?["codex"] == digest }, "未登録の codex だけ登録")
    XCTAssertEqual(invocations, [["codex"]], "既登録の claude と未検出の agy は対象外")
    XCTAssertEqual(registeredDigests, ["claude": digest, "codex": digest])

    let relaunched = makeSyncingLauncher()
    relaunched.syncAgentPluginOnLaunch()
    pumpMain(until: { relaunched.hasResolvedCatalog }, "全 CLI 登録済みの再起動")

    try write("plugins/orbe-agent-dev/mcp_config.json", #"{"mcpServers":{}}"#)
    relaunched.syncAgentPluginOnLaunch()
    pumpMain(until: { self.registeredDigests?["claude"] != digest }, "中身更新で再登録")

    XCTAssertEqual(
      invocations, [["codex"], ["claude", "codex"]],
      "全 CLI 登録済みの再起動では登録処理が走らない")
  }

  func testShowPaletteRedetectionRegistersNewlyAddedCLIWithoutRerunningRegistered() throws {
    try addFakeCLI("claude")
    configureFakeBinPATH()
    let digest = try currentPackageDigest()

    let wc = try makeSyncingController(
      AppStateFile(
        agentPluginsInstalled: true, registeredAgentPluginDigests: ["claude": digest],
        preferredLanguage: "ja"))
    pumpMain(until: { wc.agentLauncher.hasResolvedCatalog }, "初回検出完了")

    try addFakeCLI("agy")
    wc.showAgentPalette()

    pumpMain(until: { self.registeredDigests?["agy"] == digest }, "パレット再検出で agy 登録")
    XCTAssertEqual(invocations, [["agy"]], "既登録の claude は再実行しない")
    XCTAssertEqual(registeredDigests, ["claude": digest, "agy": digest])
  }

  func testPartialSyncFailurePersistsSuccessSkipsSameSessionRetryAndRetriesFailedOnNextLaunch()
    throws
  {
    let failCodex = TestScratch.caseDir.appendingPathComponent("fail-codex")
    FileManager.default.createFile(atPath: failCodex.path, contents: nil)
    try installStubScript(
      """
      for cli in "$@"; do
        echo "start $cli"
        if [ "$cli" = "codex" ] && [ -e "\(failCodex.path)" ]; then
          echo "error codex"
        elif command -v "$cli" >/dev/null 2>&1; then
          echo "installed $cli"
        else
          echo "skip-no-cli $cli"
        fi
      done
      """)
    try addFakeCLI("claude")
    try addFakeCLI("codex")
    configureFakeBinPATH()
    let digest = try currentPackageDigest()

    let first = makeSyncingLauncher()
    first.syncAgentPluginOnLaunch()
    pumpMain(until: { self.registeredDigests?["claude"] == digest }, "成功した claude だけ記録")
    XCTAssertEqual(invocations, [["claude", "codex"]])
    XCTAssertEqual(registeredDigests, ["claude": digest], "失敗した codex は記録しない")

    try FileManager.default.removeItem(at: failCodex)
    try addFakeCLI("agy")
    first.refreshDetection()
    pumpMain(until: { self.registeredDigests?["agy"] == digest }, "同一起動中に追加した agy を登録")
    XCTAssertEqual(
      invocations, [["claude", "codex"], ["agy"]], "同一起動中の再検出では失敗済み codex を繰り返さない")
    XCTAssertEqual(registeredDigests, ["claude": digest, "agy": digest])

    let second = makeSyncingLauncher()
    second.syncAgentPluginOnLaunch()
    pumpMain(until: { self.registeredDigests?["codex"] == digest }, "次回起動で失敗分のみ再試行")
    XCTAssertEqual(invocations, [["claude", "codex"], ["agy"], ["codex"]])
    XCTAssertEqual(registeredDigests, ["claude": digest, "codex": digest, "agy": digest])
  }

  func testInFlightSyncProcessesNewlyDetectedCLIAfterCurrentRunCompletes() throws {
    let started = TestScratch.caseDir.appendingPathComponent("in-flight-started")
    let gate = TestScratch.caseDir.appendingPathComponent("in-flight-gate")
    defer { FileManager.default.createFile(atPath: gate.path, contents: nil) }
    try installGatedStubScript(for: "claude", started: started, gate: gate)
    try addFakeCLI("claude")
    configureFakeBinPATH()
    let digest = try currentPackageDigest()

    let launcher = makeSyncingLauncher()
    launcher.syncAgentPluginOnLaunch()
    pumpMain(until: { FileManager.default.fileExists(atPath: started.path) }, "先行同期の開始")

    try addFakeCLI("codex")
    launcher.refreshDetection()
    pumpMain(until: { launcher.detectedCommands == ["claude", "codex"] }, "実行中の再検出完了")
    XCTAssertEqual(invocations, [["claude"]], "先行同期の完了前に並行起動しない")

    FileManager.default.createFile(atPath: gate.path, contents: nil)
    pumpMain(until: { self.registeredDigests?["codex"] == digest }, "先行完了後に増分を直列登録")
    XCTAssertEqual(invocations, [["claude"], ["codex"]])
    XCTAssertEqual(registeredDigests, ["claude": digest, "codex": digest])
  }

  func testOnboardingSavesPerCLIDigestsAndSyncsCLIDetectedDuringInstallAfterRecording() throws {
    let started = TestScratch.caseDir.appendingPathComponent("onboarding-started")
    let gate = TestScratch.caseDir.appendingPathComponent("onboarding-gate")
    defer { FileManager.default.createFile(atPath: gate.path, contents: nil) }
    try installGatedStubScript(for: "claude", started: started, gate: gate)
    try addFakeCLI("claude")
    configureFakeBinPATH()
    let digest = try currentPackageDigest()

    let wc = try makeSyncingController()
    pumpMain(
      until: {
        wc.agentLauncher.hasResolvedCatalog && AppStatePersistence.load()?.cachedShellPath != nil
      },
      "初回検出完了")
    AppStatePersistence.save(AppStateFile())

    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let previousPATH = ShellPATH.shared
    let dir = fakeBinDir.path
    ShellPATH.shared = ShellPATH(probe: {
      entered.signal()
      _ = release.wait(timeout: .now() + 10)
      return "\(dir):/usr/bin:/bin"
    })
    defer {
      release.signal()
      ShellPATH.shared = previousPATH
    }

    try addFakeCLI("codex")
    wc.showOnboardingIfNeeded()
    let onboarding = try XCTUnwrap(wc.model.onboarding)
    XCTAssertEqual(onboarding.agentCommands, ["claude"])
    XCTAssertEqual(entered.wait(timeout: .now() + 5), .success, "前提: オンボーディング中の再走査開始")

    onboarding.activate()
    XCTAssertEqual(wc.settingsStore.global[SettingKeys.defaultAgent], "claude")
    pumpMain(until: { FileManager.default.fileExists(atPath: started.path) }, "オンボーディング導入開始")

    release.signal()
    pumpMain(until: { wc.agentLauncher.detectedCommands == ["claude", "codex"] }, "導入中の再検出着地")
    XCTAssertEqual(onboarding.agentCommands, ["claude"], "導入開始後は対象一覧を書き換えない")
    XCTAssertEqual(invocations, [["claude"]], "オンボーディングの導入を記録するまで無音同期を走らせない")

    FileManager.default.createFile(atPath: gate.path, contents: nil)
    pumpMain(
      until: { self.registeredDigests?["codex"] == digest }, "導入の記録後に導入中検出の codex を無音同期")
    XCTAssertEqual(AppStatePersistence.load()?.agentPluginsInstalled, true)
    XCTAssertEqual(
      invocations, [["claude"], ["codex"]], "オンボーディングは導入した CLI だけを記録し、残りを無音同期へ渡す")
    XCTAssertEqual(registeredDigests, ["claude": digest, "codex": digest])
    XCTAssertEqual(onboarding.statuses, ["claude": .done], "無音同期は進み具合の表示を変えない")

    pumpMain(until: { wc.model.onboarding == nil }, "オンボーディング終了")
    XCTAssertEqual(wc.presentedOverlay, .none)
  }

  func testFirstLaunchOnboardingClosesWithoutRecordOnNoCLIPartialFailureOrAllSkipped() throws {
    configureFakeBinPATH()
    _ = try runFirstLaunchUntilOnboardingCloses(detecting: [])
    XCTAssertEqual(invocations, [], "CLI が無ければ導入を走らせずに閉じる")
    XCTAssertNil(AppStatePersistence.load()?.agentPluginsInstalled, "CLI が無ければ完了印を残さない")

    try addFakeCLI("claude")
    try addFakeCLI("codex")
    try installStubScript(
      """
      for cli in "$@"; do
        echo "start $cli"
        if [ "$cli" = "codex" ]; then
          echo "error codex"
        else
          echo "installed $cli"
        fi
      done
      """)
    let partialModel = try runFirstLaunchUntilOnboardingCloses(detecting: ["claude", "codex"])
    XCTAssertEqual(invocations, [["claude", "codex"]], "前提: 一部失敗ケースの install.sh 実行")
    XCTAssertEqual(
      partialModel.statuses, ["claude": .done, "codex": .failed], "前提: claude 完了・codex 失敗")
    XCTAssertNil(AppStatePersistence.load()?.agentPluginsInstalled, "一部失敗では完了印を残さない")
    XCTAssertNil(registeredDigests, "一部失敗では指紋を残さない")

    try installStubScript(
      """
      for cli in "$@"; do
        echo "start $cli"
        echo "skip-no-cli $cli"
      done
      """)
    let skippedModel = try runFirstLaunchUntilOnboardingCloses(detecting: ["claude", "codex"])
    XCTAssertEqual(
      invocations, [["claude", "codex"], ["claude", "codex"]],
      "前提: 全スキップケースの install.sh 実行")
    XCTAssertEqual(
      skippedModel.statuses, ["claude": .skipped, "codex": .skipped], "前提: 全 CLI スキップ")
    XCTAssertNil(AppStatePersistence.load()?.agentPluginsInstalled, "全スキップでは完了印を残さない")
    XCTAssertNil(registeredDigests, "全スキップでは指紋を残さない")
  }

  private func runFirstLaunchUntilOnboardingCloses(detecting commands: [String]) throws
    -> OnboardingModel
  {
    let wc = try makeSyncingController(AppStateFile())
    try XCTUnwrap(wc.model.languageSelect, "前提: 初回起動は言語の選択から始まる").activate()
    let onboarding = try XCTUnwrap(wc.model.onboarding, "言語を選ぶとオンボーディングへ進む")
    XCTAssertTrue(onboarding.detecting, "前提: 検出が終わる前にオンボーディングが出る")
    pumpMain(until: { !onboarding.detecting }, "検出が終わると確定できる")
    XCTAssertEqual(onboarding.agentCommands, commands, "検出した CLI を一覧に出す")
    onboarding.activate()
    pumpMain(until: { wc.model.onboarding == nil }, "オンボーディング終了")
    return onboarding
  }
}
