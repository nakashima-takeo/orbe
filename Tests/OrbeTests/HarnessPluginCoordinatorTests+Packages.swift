import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessPluginCoordinatorTests {
  func testPackageInUseIsKeptUntilItsLastUserGoesAway() throws {
    let env = makeEnv()
    let remote = try HarnessPluginRemoteFixture()
    try remote.manifest("kit")
    try remote.skill("review")
    let started = TestScratch.caseDir.appendingPathComponent("hook-started").path
    let finishes = TestScratch.caseDir.appendingPathComponent("hook-finishes").path
    try ExtensionCatalogFixture.executable(
      at: remote.repository.dir.appendingPathComponent("wait"),
      """
      : > '\(started)'
      waited=0
      while [ ! -e '\(finishes)' ] && [ "$waited" -lt 600 ]; do sleep 0.05; waited=$((waited+1)); done
      """)
    try ExtensionCatalogFixture.hooks(
      in: remote.repository.dir, #"{"hooks": {"Stop": [{"command": "${PLUGIN_ROOT}/wait"}]}}"#)
    let first = remote.publish()
    _ = try registerAll(remote, env)
    var provider: HarnessContextProvider? = env.makeProvider()
    guard case .available(let skill) = provider?.resolveSkill(name: "kit:review") else {
      return XCTFail("前提: スキルの場所を渡す")
    }
    env.runtime.hookRunner.emit(
      .stop,
      context: HarnessHookSessionContext(
        conversationId: "C1", sessionId: "s1", cwd: "/", kind: .claude, isRoot: true, agent: nil),
      source: provider?.captureHookResolutionSource() ?? HarnessHookResolutionSource.none)
    pumpMain(until: { FileManager.default.fileExists(atPath: started) }, "フックの開始")
    try remote.skill("review", body: "次の本文")
    let second = remote.publish()

    _ = try finish(env.coordinator.update("kit"))
    pumpMain(until: { !env.coordinator.hasPendingWork }, "回収の終わり")
    XCTAssertEqual(packages(), ["kit/\(first)", "kit/\(second)"].sorted())
    XCTAssertTrue(FileManager.default.fileExists(atPath: skill.directory))

    provider = nil
    env.coordinator.collectUnused()
    pumpMain(until: { !env.coordinator.hasPendingWork }, "回収の終わり")
    XCTAssertEqual(
      packages(), ["kit/\(first)", "kit/\(second)"].sorted(), "フックの実行中は残す")
    try Data().write(to: URL(fileURLWithPath: finishes))
    pumpMain(until: { self.packages() == ["kit/\(second)"] }, "使い終わった版の回収")
  }

  func testLaunchCollectsFoldersWithoutARegistrationAndConnectsOnlyIfAllowed() throws {
    let (controller, env) = try makeWindow()
    let remote = try HarnessPluginRemoteFixture()
    try remote.manifest("kit")
    try remote.skill("review")
    let commit = remote.publish()
    _ = try registerAll(remote, env)
    try env.coordinator.setAutoUpdate("kit", true)
    let connections = remote.connections
    let root = try XCTUnwrap(HarnessPluginPackage.root)
    let unused = String(repeating: "a", count: 40)
    for path in [
      "kit/\(unused)/plugin", "gone/\(commit)/plugin", ".staging/interrupted/repo",
      ".staging/trash-old/plugin",
    ] {
      try FileManager.default.createDirectory(
        at: root.appendingPathComponent(path), withIntermediateDirectories: true)
    }

    controller.startHarnessPluginMaintenance()

    pumpMain(until: { self.packages() == ["kit/\(commit)"] && self.stagings().isEmpty }, "回収")
    pumpMain(until: { !env.coordinator.hasPendingWork }, "回収の終わり")
    nextTurn()
    XCTAssertFalse(env.coordinator.hasPendingWork)
    XCTAssertEqual(
      remote.connections, connections,
      "隔離起動では接続しない。接続を許すときは testAutomaticChecksRunAtLaunchAndEveryHour が同じ起動で接続を確かめる")
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: root.appendingPathComponent("gone").path))
  }

  func testCancelledCollectionReportsAnUnsafePathButNotCancellation() async throws {
    let folder = try HarnessPluginPackageStore.createStaging("unused")
    func collectWhileCancelled() async -> [any Error] {
      let task = Task { @MainActor in
        var failures: [any Error] = []
        await HarnessPluginCoordinator.removeUnusedFolders(["unused"]) { failures.append($0) }
        return failures
      }
      task.cancel()
      return await task.value
    }

    let cancelled = await collectWhileCancelled()
    XCTAssertTrue(cancelled.isEmpty, "\(cancelled)")
    XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))

    let staging = folder.deletingLastPathComponent()
    try FileManager.default.removeItem(at: staging)
    try Data().write(to: URL(fileURLWithPath: staging.path, isDirectory: false))
    let failures = await collectWhileCancelled()
    guard case .unsafePath? = failures.first as? HarnessManagedDirectory.Failure else {
      return XCTFail("終了処理中のパス検証失敗の報告が必要です。\(failures)")
    }
  }

  func testCollectionLeavesTheRegistrationInProgressAlone() throws {
    let env = makeEnv()
    let folder = TestScratch.caseDir.appendingPathComponent("local", isDirectory: true)
    try ExtensionCatalogFixture.skill(in: folder, "review")
    _ = try finish(env.coordinator.registerLocal(folder.path))
    let remote = try HarnessPluginRemoteFixture()
    try remote.manifest("kit")
    try remote.skill("review")
    let commit = remote.publish()
    remote.acceptWebURLs()
    let input = try XCTUnwrap(
      HarnessPluginRemoteInput("https://github.com/acme/kit/tree/\(commit)"))
    let progress = HarnessPluginProgress()

    try remote.holdConnections()
    let fetching = env.coordinator.fetch(input, mode: .detached, progress: progress)
    pumpMain(until: { remote.connections == 1 }, "取得の開始")
    let working = stagings()
    XCTAssertEqual(working.count, 1, "前提: 作業場所を作ってから取得する")
    try FileManager.default.createDirectory(
      at: XCTUnwrap(HarnessPluginPackage.root).appendingPathComponent(".staging/interrupted"),
      withIntermediateDirectories: true)
    try env.coordinator.unregister("local")
    pumpMain(until: { self.stagings() == working }, "残った作業場所の回収")
    try remote.releaseConnections()

    let fetched = try finish(fetching)
    let report = try finish(
      env.coordinator.register(
        fetched, plugins: [], autoUpdate: false, mode: .detached, progress: progress))
    XCTAssertEqual(report.registered.map(\.id), ["kit"])
    XCTAssertEqual(env.skillBody("kit:review"), "本文")
  }

  func testTerminationStopsTheFetchInProgressAndRefusesLaterChanges() throws {
    let env = makeEnv()
    let remote = try HarnessPluginRemoteFixture()
    try remote.skill("review")
    remote.publish()
    XCTAssertFalse(env.runtime.needsDeferredShutdown)
    try remote.holdConnections()
    let input = try XCTUnwrap(HarnessPluginRemoteInput(remote.url))
    let fetching = env.coordinator.fetch(
      input, mode: .detached, progress: HarnessPluginProgress())
    pumpMain(until: { remote.connections == 1 }, "取得の開始")
    XCTAssertTrue(env.runtime.needsDeferredShutdown)

    HarnessEngineTestSupport.awaitMainVoid { await env.runtime.beginShutdownAll().value }

    XCTAssertFalse(env.runtime.needsDeferredShutdown, "応答しない接続を待たずに終える")
    XCTAssertThrowsError(try finish(fetching)) {
      XCTAssertEqual($0 as? HarnessPluginError, .cancelled)
    }
    let refused = env.coordinator.fetch(
      input, mode: .detached, progress: HarnessPluginProgress())
    XCTAssertThrowsError(try finish(refused)) {
      XCTAssertEqual($0 as? HarnessPluginError, .unavailable)
    }
    XCTAssertEqual(remote.connections, 1)
    try remote.releaseConnections()
  }
}
