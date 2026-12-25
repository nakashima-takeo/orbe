import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// アダプタの自動導入を始める条件——未導入のものだけが対象になること、利用者が入れないと決めたものを入れ直さないこと、
/// Node.js の無い Mac で `npx` 配布を始めないこと、隔離起動で何もしないこと——を守る。
///
/// 壊れると何が起きるか: 自分で用意したアダプタがあるのに別のものを取得する。削除・キャンセルしたアダプタが、起動や
/// `⌘⇧A` のたびに入り直す。導入できない CLI が使えるように見えて選ばれ、送信が失敗する。検証用に起動した Orbe が、
/// 起動のたびに外部から取得する。
@MainActor
final class HarnessAdapterAutoInstallTests: OrbeTestCase {
  private typealias Support = HarnessAdapterTestSupport

  private static let allCLIs = Set(HarnessAgentKind.allCases)
  private static let script = "#!/bin/sh\nexit 0\n"
  private let defaults = EffectiveSettings(SettingsLayer())

  private func openRuntime(_ transport: StubHarnessAdapterHTTPTransport) -> HarnessRuntime {
    HarnessAdapterHTTPTransportFactory.makeOverride = { transport }
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    runtime.installsAdaptersAutomatically = true
    runtime.allWorkspaceSettings = { [defaults] in [defaults] }
    return runtime
  }

  private func managesInstallation(_ runtime: HarnessRuntime, _ kind: HarnessAgentKind) -> Bool {
    if case .installed? = runtime.inspectAdapters(settings: defaults)[kind]?.managedState {
      return true
    }
    return false
  }

  /// 検出できた CLI のうち、カスタムコマンドでも PATH でも解決できない workspace が 1 つでもあるものだけを導入する。
  /// 対象が無ければ Registry も確認しない。
  func testInstallsOnlyDetectedCLIsWhoseAdapterIsMissingInSomeWorkspace() throws {
    let bin = TestScratch.caseDir.appendingPathComponent("bin", isDirectory: true)
    try Support.makeExecutable(in: bin, name: HarnessAgentKind.codex.pathExecutable)
    try Support.makeExecutable(in: bin, name: HarnessAgentKind.agy.pathExecutable)
    Support.useShellPath("\(bin.path):/usr/bin:/bin")
    let runtime = openRuntime(
      try Support.makeRegistryTransport(
        Dictionary(uniqueKeysWithValues: Self.allCLIs.map { ($0, .binary(script: Self.script)) })))
    defer { runtime.finalizeForTermination() }
    let coordinator = runtime.adapterCoordinator
    var layer = SettingsLayer()
    layer[SettingKeys.harnessAdapterCommandClaude] = "my-claude-acp"
    let customized = EffectiveSettings(layer)

    runtime.allWorkspaceSettings = { [customized] }
    runtime.installMissingAdapters(forDetected: Self.allCLIs)
    XCTAssertFalse(coordinator.hasPendingWork, "どの CLI も解決できれば、Registry も確認しない")

    runtime.allWorkspaceSettings = { [customized, defaults] in [customized, defaults] }
    runtime.installMissingAdapters(forDetected: [.codex, .agy])
    XCTAssertFalse(coordinator.hasPendingWork, "検出できていない CLI は対象にしない")

    runtime.installMissingAdapters(forDetected: Self.allCLIs)
    XCTAssertTrue(
      coordinator.hasPendingWork,
      "対象があれば、呼び出しの中で確認を始める。これが待たずには成り立たなくなれば、上の 2 つを確かめる時点も正しくなくなる")
    pumpMain(until: { managesInstallation(runtime, .claude) }, "未導入の claude を導入する")
    pumpMain(until: { !coordinator.hasActiveOperations }, "同時に始まった導入がすべて終わる")
    XCTAssertFalse(managesInstallation(runtime, .codex))
    XCTAssertFalse(managesInstallation(runtime, .agy))
  }

  /// 導入のキャンセルと削除は、その CLI を再起動の後も自動導入の対象から外す。設定画面から導入すると対象に戻る。
  func testCancelledOrRemovedAdapterStaysOutUntilUserInstallsIt() throws {
    let gate = AsyncGate()
    let fails = LockedBox(false)
    let transport = try Support.makeRegistryTransport(
      [.claude: .binary(script: Self.script)],
      beforeDownload: {
        _ = await gate.wait()
        try Task.checkCancellation()
        if fails.get() { throw HarnessAdapterError.httpError(statusCode: 500) }
      })
    let first = openRuntime(transport)
    first.installMissingAdapters(forDetected: [.claude])
    pumpMain(until: { gate.hasEntered }, "自動導入が始まる")
    first.adapterCoordinator.cancel(kind: .claude)
    pumpMain(until: { !first.adapterCoordinator.hasActiveOperations }, "キャンセルが終わる")
    first.installMissingAdapters(forDetected: [.claude])
    XCTAssertFalse(first.adapterCoordinator.hasPendingWork, "キャンセルした CLI は入れ直さない")
    first.finalizeForTermination()

    let relaunched = openRuntime(transport)
    defer { relaunched.finalizeForTermination() }
    let coordinator = relaunched.adapterCoordinator
    relaunched.installMissingAdapters(forDetected: [.claude])
    XCTAssertFalse(coordinator.hasPendingWork, "再起動しても入れ直さない")

    gate.release()
    coordinator.fetchRegistry()
    pumpMain(until: { coordinator.registrySnapshot != nil }, "Registry の確認")
    coordinator.install(kind: .claude)
    pumpMain(until: { managesInstallation(relaunched, .claude) }, "利用者の操作では導入できる")
    pumpMain(until: { !coordinator.hasActiveOperations }, "導入が終わる")
    coordinator.uninstall(kind: .claude)
    pumpMain(until: { !coordinator.hasActiveOperations }, "削除が終わる")
    relaunched.installMissingAdapters(forDetected: [.claude])
    XCTAssertFalse(coordinator.hasPendingWork, "削除した CLI は入れ直さない")

    fails.set(true)
    coordinator.install(kind: .claude)
    pumpMain(until: { coordinator.errorByKind[.claude] != nil }, "利用者の操作による導入が失敗する")
    relaunched.installMissingAdapters(forDetected: [.claude])
    XCTAssertTrue(
      coordinator.hasPendingWork,
      "利用者が導入を選んだ CLI は、自動導入の対象に戻る。これが待たずには成り立たなくなれば、上の「入れ直さない」を"
        + "確かめる時点も正しくなくなる")
  }

  /// アプリの終了で途切れた自動導入は、次の起動の検出でやり直す。
  func testInstallInterruptedByTerminationRestartsOnNextLaunch() throws {
    let gate = AsyncGate()
    let transport = try Support.makeRegistryTransport(
      [.claude: .binary(script: Self.script)],
      beforeDownload: {
        _ = await gate.wait()
        try Task.checkCancellation()
      })
    let first = openRuntime(transport)
    first.installMissingAdapters(forDetected: [.claude])
    pumpMain(until: { gate.hasEntered }, "自動導入が始まる")
    try HarnessEngineTestSupport.awaitMain { await first.beginShutdownAll().value }
    first.finalizeForTermination()
    XCTAssertFalse(managesInstallation(first, .claude), "前提: 導入は終わっていない")

    gate.release()
    let relaunched = openRuntime(transport)
    defer { relaunched.finalizeForTermination() }
    relaunched.installMissingAdapters(forDetected: [.claude])
    pumpMain(until: { managesInstallation(relaunched, .claude) }, "次の起動で導入する")
  }

  /// `npx` 配布のアダプタは、Node.js と `npm` が PATH にそろうまで導入を始めず、使えるものとしても扱わない。
  func testNPXAdapterIsInstalledOnlyWithNodeToolchain() throws {
    let runner = StubHarnessAdapterNPXRunner { _ in throw CancellationError() }
    HarnessAdapterNPXRunnerFactory.makeOverride = { runner }
    let gate = AsyncGate()
    let runtime = openRuntime(
      try Support.makeRegistryTransport(
        [.claude: .binary(script: Self.script), .codex: .npx(package: "@scope/codex-acp@1.0.0")],
        beforeDownload: { _ = await gate.wait() }))
    defer {
      gate.release()
      runtime.finalizeForTermination()
    }

    runtime.installMissingAdapters(forDetected: [.claude, .codex])
    pumpMain(until: { gate.hasEntered }, "Node.js の要らない claude の導入が始まる")
    XCTAssertEqual(
      runtime.inspectAdapters(settings: defaults)[.codex]?.isAvailable, false,
      "同じ呼び出しで始まるはずの codex は、導入を始めていない")
    XCTAssertNil(runtime.adapterCoordinator.errorByKind[.codex], "開始して失敗した跡も無い")

    let toolchain = try Support.makeToolchainDir()
    Support.useShellPath("\(toolchain.path):/usr/bin:/bin")
    runtime.installMissingAdapters(forDetected: [.claude, .codex])
    pumpMain(until: { !runner.invocations.get().isEmpty }, "Node.js と npm がそろえば導入を始める")
  }

  /// 隔離起動は既定で、未導入の CLI があっても Registry を確認せず、導入しない。
  func testIsolatedLaunchDoesNotInstallByDefault() {
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer { runtime.finalizeForTermination() }
    runtime.allWorkspaceSettings = { [defaults] in [defaults] }

    runtime.installMissingAdapters(forDetected: Self.allCLIs)
    XCTAssertFalse(runtime.adapterCoordinator.hasPendingWork)

    runtime.installsAdaptersAutomatically = true
    runtime.installMissingAdapters(forDetected: Self.allCLIs)
    XCTAssertTrue(
      runtime.adapterCoordinator.hasPendingWork, "対照の確認: 有効なら、呼び出しの中で Registry の確認を始める")
  }
}
