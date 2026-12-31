import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class HarnessRuntimeAndTerminationTests: OrbeTestCase {
  typealias Support = HarnessEngineTestSupport
  typealias AdapterSupport = HarnessAdapterTestSupport

  var repo: TempGitRepo!

  override func setUpWithError() throws {
    try super.setUpWithError()
    repo = try TempGitRepo()
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
  }

  func restoreWorkspaces(_ workspaces: [WorkspaceState], active: Int = 0) throws
    -> WindowController
  {
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: active, workspaces: workspaces)
    try JSONEncoder().encode(file).write(to: workspacesFile())
    return WindowController(window: OrbeWindowFake(), terminals: TabTerminalsFake())
  }

  func testLaunchPruneRunsOnceWithoutNetworkAndWeakRegistryFailsClosed() throws {
    let adaptersDir = try harnessAdaptersFolder()

    let emptyRuntime = HarnessRuntime.open(for: .absentOrEmpty)
    let emptyTask = try XCTUnwrap(emptyRuntime.pruneUnusedAdaptersOnLaunch())
    Support.awaitMainVoid { await emptyTask.value }
    emptyRuntime.finalizeForTermination()
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: adaptersDir.path),
      "adapters/ 不在時は起動時 prune でディレクトリを作成しない")

    try AdapterSupport.seedManagedBinary(
      in: adaptersDir, seed: .init(kind: .claude, version: "1.0.0"))
    let firstStale = adaptersDir.appendingPathComponent(
      "claude/versions/\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: firstStale, withIntermediateDirectories: true)

    let onceRuntime = HarnessRuntime.open(for: .absentOrEmpty)
    defer { onceRuntime.finalizeForTermination() }
    let firstTask = try XCTUnwrap(onceRuntime.pruneUnusedAdaptersOnLaunch())
    Support.awaitMainVoid { await firstTask.value }
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: firstStale.path),
      "初回の起動時 prune で未使用世代が回収される")

    let secondStale = adaptersDir.appendingPathComponent(
      "claude/versions/\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: secondStale, withIntermediateDirectories: true)
    XCTAssertNil(
      onceRuntime.pruneUnusedAdaptersOnLaunch(),
      "2 回目の pruneUnusedAdaptersOnLaunch は 1 回限り契約で nil を返す")
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: secondStale.path),
      "2 回目の呼出では追加回収しない")

    onceRuntime.finalizeForTermination()
    var ownedRuntime: HarnessRuntime? = HarnessRuntime.open(for: .absentOrEmpty)
    let leakedManager = try XCTUnwrap(ownedRuntime).adapterManager
    XCTAssertFalse(leakedManager.isKindInUse(.claude), "解放前は未使用なので false")
    XCTAssertTrue(leakedManager.canMutateAdapters)
    ownedRuntime?.finalizeForTermination()
    ownedRuntime = nil
    XCTAssertTrue(
      leakedManager.isKindInUse(.claude), "hubRegistry 弱参照失効後は isKindInUse が fail-closed で true")
    XCTAssertFalse(leakedManager.canMutateAdapters, "終了後は canMutateAdapters も false")
    Support.awaitMainVoid { await leakedManager.pruneUnusedGenerations(for: [.claude]) }
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: secondStale.path),
      "hubRegistry 失効時は fail-closed（true）で旧世代を保護する")

    let liveRuntime = HarnessRuntime.open(for: .absentOrEmpty)
    defer { liveRuntime.finalizeForTermination() }
    XCTAssertFalse(liveRuntime.adapterManager.isKindInUse(.claude))
    Support.awaitMainVoid {
      await liveRuntime.adapterManager.pruneUnusedGenerations(for: [.claude])
    }
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: secondStale.path),
      "対の検証: 生存中 hubRegistry では同じ旧世代が回収される")
  }

  func testAppDelegateDefersQuitForActiveAdapterTaskAndReleasesBothDBLocks() throws {
    let gate = AsyncGate()
    let previousFactory = HarnessAdapterHTTPTransportFactory.makeOverride
    HarnessAdapterHTTPTransportFactory.makeOverride = {
      StubHarnessAdapterHTTPTransport(fetch: { _, _ in
        _ = await gate.wait(resumeOnCancel: false)
        try Task.checkCancellation()
        return Data(#"{"agents":[]}"#.utf8)
      })
    }
    defer {
      HarnessAdapterHTTPTransportFactory.makeOverride = previousFactory
      gate.release()
    }

    let wc = try restoreWorkspaces([
      WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])
    ])
    defer { wc.session.finalizeHarnessForTermination() }

    let fetchTask = Task { @MainActor in
      _ = try? await wc.harnessAdapterManager.fetchRegistry()
    }
    defer { fetchTask.cancel() }
    pumpMain(
      until: { gate.hasEntered && wc.harnessAdapterManager.hasActiveTasks }, "adapterManager 開始")
    XCTAssertFalse(wc.hasAnyLiveHarnessEntries, "前提: 生存ハブは 0 件")
    XCTAssertTrue(wc.session.needsDeferredHarnessShutdown, "hasActiveTasks により遅延終了対象になる")

    let delegate = AppDelegate.failingOnConfirmation()
    var busyPrompts = 0
    var replies: [Bool] = []
    delegate.confirmBusy = { _, _ in
      busyPrompts += 1
      return true
    }
    delegate.replyToShouldTerminate = { replies.append($0) }

    XCTAssertEqual(delegate.handleShouldTerminate(windowController: wc), .terminateLater)
    XCTAssertEqual(busyPrompts, 0, "アダプタ管理タスクのみでは確認モーダルを出さない")
    XCTAssertTrue(gate.wasCancelled, "終了処理開始時に同期でアダプタ管理タスクへキャンセルが伝播")
    nextTurn()
    XCTAssertTrue(replies.isEmpty, "タスク回収完了前には reply(true) を呼ばない")

    gate.release()
    pumpMain(until: { delegate.terminationState == .readyToTerminate }, "タスク回収完了")
    XCTAssertEqual(replies, [true], "回収完了後に reply(true) を 1 回だけ呼ぶ")
    XCTAssertFalse(wc.session.needsDeferredHarnessShutdown)

    wc.session.finalizeHarnessForTermination()
    let reopenedConv = HarnessConversationStore.open(pruneOnOpen: false)
    defer { reopenedConv.close() }
    let reopenedConfig = HarnessConfigStore.open()
    defer { reopenedConfig.close() }
    XCTAssertTrue(reopenedConv.isAvailable, "終了時に会話 DB の排他ロックが解放される")
    XCTAssertTrue(reopenedConfig.isAvailable, "終了時に設定 DB の排他ロックが解放される")
  }

  func testCloseWorkspaceDeletesHarnessConfigWithoutHarnessTabsAndSurvivesUnavailableDB() throws {
    let dirA = TestScratch.caseDir.appendingPathComponent("ws-a", isDirectory: true)
    let dirB = TestScratch.caseDir.appendingPathComponent("ws-b", isDirectory: true)
    try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)

    let wc = try restoreWorkspaces([
      WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: []),
      WorkspaceState(name: "drop", rootPath: dirA.path, activeTab: 0, tabs: []),
      WorkspaceState(name: "keep", rootPath: dirB.path, activeTab: 0, tabs: []),
    ])
    defer { wc.session.finalizeHarnessForTermination() }

    let dropId = wc.workspaces[1].id
    let keepId = wc.workspaces[2].id
    let chain = [HarnessFallbackCandidate(kind: .codex, model: "gpt-5.4")]
    try wc.harnessConfigStore.setGlobalFallbackPriority(chain)
    try wc.harnessConfigStore.setPluginEnabled(false, for: "tools", scope: .workspace(dropId))
    try wc.harnessConfigStore.setPluginEnabled(false, for: "tools", scope: .workspace(keepId))
    try wc.harnessConfigStore.setInstruction("global-rule", scope: .global)
    try wc.harnessConfigStore.setInstruction("drop-rule", scope: .workspace(dropId))
    try wc.harnessConfigStore.setInstruction("keep-rule", scope: .workspace(keepId))

    wc.session.closeWorkspace(1, origin: .controlAPI)
    XCTAssertEqual(wc.harnessConfigStore.disabledPlugins(workspaceId: dropId), [])
    XCTAssertNil(wc.harnessConfigStore.instruction(scope: .workspace(dropId)))
    XCTAssertEqual(wc.harnessConfigStore.disabledPlugins(workspaceId: keepId), ["tools"])
    XCTAssertEqual(wc.harnessConfigStore.instruction(scope: .workspace(keepId)), "keep-rule")
    XCTAssertEqual(wc.harnessConfigStore.snapshot().globalFallbackPriority, chain)
    XCTAssertEqual(wc.harnessConfigStore.instruction(scope: .global), "global-rule")

    try assertRemovalBlockerPreservesWorkspaceConfig(in: wc)

    _ = wc.session.createWorkspace(name: "extra", rootPath: dirB.path)
    wc.harnessConfigStore.close()
    XCTAssertFalse(wc.harnessConfigStore.isAvailable)
    let countBefore = wc.workspaces.count
    wc.session.closeWorkspace(wc.workspaces.count - 1, origin: .controlAPI)
    XCTAssertEqual(wc.workspaces.count, countBefore - 1, "config DB 不達でも workspace 削除は完走する")
  }
}

extension HarnessRuntimeAndTerminationTests {
  func testLaunchPruneFailsClosedWhenEitherDatabaseLockIsUnavailable() throws {
    let adaptersDir = try harnessAdaptersFolder()
    try AdapterSupport.seedManagedBinary(
      in: adaptersDir, seed: .init(kind: .claude, version: "1.0.0"))
    let staleGen = adaptersDir.appendingPathComponent(
      "claude/versions/\(UUID().uuidString)", isDirectory: true)
    let stagingEntry = adaptersDir.appendingPathComponent(
      ".staging/claude-\(UUID().uuidString)", isDirectory: true)
    let plugin = try XCTUnwrap(HarnessPluginPackage.root).appendingPathComponent(
      "kit/\(String(repeating: "a", count: 40))/plugin", isDirectory: true)
    for folder in [staleGen, stagingEntry, plugin] {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    do {
      let convBlocker = HarnessConversationStore.open(pruneOnOpen: false)
      defer { convBlocker.close() }
      let runtime = HarnessRuntime.open(for: .absentOrEmpty)
      defer { runtime.finalizeForTermination() }
      XCTAssertFalse(runtime.conversationStore.isAvailable, "前提: 会話 DB ロック取得不可")
      XCTAssertNil(runtime.pruneUnusedAdaptersOnLaunch(), "会話 DB 不達時は起動時 prune しない")
      runtime.pluginCoordinator.startMaintenance(updatesAutomatically: false)
      nextTurn()
      XCTAssertFalse(runtime.pluginCoordinator.hasPendingWork)
      for folder in [staleGen, stagingEntry, plugin] {
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
      }
    }

    do {
      let configBlocker = HarnessConfigStore.open()
      defer { configBlocker.close() }
      let runtime = HarnessRuntime.open(for: .absentOrEmpty)
      defer { runtime.finalizeForTermination() }
      XCTAssertFalse(runtime.configStore.isAvailable, "前提: 設定 DB ロック取得不可")
      XCTAssertNil(runtime.pruneUnusedAdaptersOnLaunch(), "設定 DB 不達時は起動時 prune しない")
      runtime.pluginCoordinator.startMaintenance(updatesAutomatically: false)
      nextTurn()
      XCTAssertFalse(runtime.pluginCoordinator.hasPendingWork)
      for folder in [staleGen, stagingEntry, plugin] {
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
      }
    }

    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer { runtime.finalizeForTermination() }
    let task = try XCTUnwrap(runtime.pruneUnusedAdaptersOnLaunch())
    Support.awaitMainVoid { await task.value }
    runtime.pluginCoordinator.startMaintenance(updatesAutomatically: false)
    nextTurn()
    XCTAssertTrue(runtime.pluginCoordinator.hasPendingWork, "DB が使えれば、同じ時点で回収を始めている")
    pumpMain(until: { !runtime.pluginCoordinator.hasPendingWork }, "プラグインの回収の終わり")
    for folder in [staleGen, stagingEntry, plugin] {
      XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }
  }

  func testFinalizeForTerminationCancelsActiveAdapterManagerTasksSynchronously() throws {
    let gate = AsyncGate()
    let previousFactory = HarnessAdapterHTTPTransportFactory.makeOverride
    HarnessAdapterHTTPTransportFactory.makeOverride = {
      StubHarnessAdapterHTTPTransport(fetch: { _, _ in
        _ = await gate.wait(resumeOnCancel: true)
        try Task.checkCancellation()
        return Data(#"{"agents":[]}"#.utf8)
      })
    }
    defer {
      HarnessAdapterHTTPTransportFactory.makeOverride = previousFactory
      gate.release()
    }

    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    var finished = false
    let fetchTask = Task { @MainActor in
      _ = try? await runtime.adapterManager.fetchRegistry()
      finished = true
    }
    defer { fetchTask.cancel() }
    pumpMain(
      until: { gate.hasEntered && runtime.adapterManager.hasActiveTasks },
      "adapterManager タスクが進行中へ到達")

    runtime.finalizeForTermination()
    XCTAssertTrue(gate.wasCancelled, "finalizeForTermination は同期で adapterManager タスクをキャンセルする")
    pumpMain(until: { finished }, "キャンセルされた fetch タスクが回収完了する")
  }

  func testAdapterMutationsFailClosedWhenEitherDatabaseLockIsUnavailable() throws {
    let adaptersDir = try harnessAdaptersFolder()
    try AdapterSupport.seedManagedBinary(
      in: adaptersDir, seed: .init(kind: .claude, version: "1.0.0"))
    let activeGen = try AdapterSupport.currentGenerationDir(for: .claude, in: adaptersDir)
    let staleGen = adaptersDir.appendingPathComponent(
      "claude/versions/\(UUID().uuidString)", isDirectory: true)
    let stagingEntry = adaptersDir.appendingPathComponent(
      ".staging/claude-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: staleGen, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: stagingEntry, withIntermediateDirectories: true)

    let entryV2 = AdapterSupport.makeBinaryEntry(
      kind: .claude, version: "2.0.0", sha256: String(repeating: "a", count: 64))
    let prevFactory = HarnessAdapterHTTPTransportFactory.makeOverride
    HarnessAdapterHTTPTransportFactory.makeOverride = {
      StubHarnessAdapterHTTPTransport(fetch: { _, _ in Data(#"{"agents":[]}"#.utf8) })
    }
    defer { HarnessAdapterHTTPTransportFactory.makeOverride = prevFactory }

    for holdConversationDB in [true, false] {
      let convBlocker = holdConversationDB ? HarnessConversationStore.open(pruneOnOpen: false) : nil
      let configBlocker = holdConversationDB ? nil : HarnessConfigStore.open()
      defer {
        convBlocker?.close()
        configBlocker?.close()
      }
      let runtime = HarnessRuntime.open(for: .absentOrEmpty)
      defer { runtime.finalizeForTermination() }

      XCTAssertFalse(runtime.adapterManager.canMutateAdapters)
      XCTAssertFalse(runtime.adapterCoordinator.canMutateAdapters)
      assertThrowsMutationUnavailable { try await runtime.adapterManager.install(entryV2) }
      assertThrowsMutationUnavailable { try await runtime.adapterManager.update(using: entryV2) }
      assertThrowsMutationUnavailable { try await runtime.adapterManager.uninstall(.claude) }
      let snapshot = try Support.awaitMain { try await runtime.adapterManager.fetchRegistry() }
      XCTAssertEqual(
        snapshot.entries.count, HarnessAgentKind.allCases.count, "読み取り専用 fetchRegistry は維持")
      Support.awaitMainVoid {
        await runtime.adapterManager.pruneUnusedGenerations(for: [.claude])
      }
      XCTAssertTrue(FileManager.default.fileExists(atPath: activeGen.path), "現行世代を破壊しない")
      XCTAssertTrue(FileManager.default.fileExists(atPath: staleGen.path), "旧世代を破壊しない")
      XCTAssertTrue(
        FileManager.default.fileExists(atPath: stagingEntry.path), "進行中 .staging を破壊しない")
    }

    let liveRuntime = HarnessRuntime.open(for: .absentOrEmpty)
    defer { liveRuntime.finalizeForTermination() }
    XCTAssertTrue(liveRuntime.adapterManager.canMutateAdapters)
    XCTAssertTrue(liveRuntime.adapterCoordinator.canMutateAdapters)
  }

  private func assertThrowsMutationUnavailable<T: Sendable>(
    _ work: @escaping @MainActor () async throws -> T,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    XCTAssertThrowsError(try Support.awaitMain(work), file: file, line: line) { error in
      XCTAssertEqual(
        error as? HarnessAdapterError, .mutationUnavailable, file: file, line: line)
    }
  }
}
