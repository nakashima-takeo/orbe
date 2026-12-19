import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessRuntime` の弱参照失効時 fail-closed・起動時 1 回限りの旧世代回収、
/// `HarnessAdapterManager.hasActiveTasks` を含む `AppDelegate` の遅延終了ゲート・両 DB ロック解放、
/// およびハーネスタブ 0 枚の workspace 削除での `harnessConfigStore` 孤立設定回収を守る。
///
/// 壊れると何が起きるか。`hubRegistry` 解放後に `prune` が使用中世代を誤削除する。
/// 起動時回収が外部通信や空ディレクトリ作成を起こすか多重起動する。
/// アダプタ管理タスク実行中の終了が早抜けして破損導入物を残す。
/// ハーネスタブを閉じた後に workspace を消すと孤立設定行が DB に永久残留し、DB 不達で workspace 削除まで詰まる。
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
    return WindowController(window: OrbeWindowFake())
  }

  /// 起動時 `pruneUnusedAdaptersOnLaunch()` が `adapters/` 不在時は無作成・無通信で終え、
  /// 旧世代回収を最大 1 回だけ実行すること、および `hubRegistry` 弱参照失効時の fail-closed（`true`）を守る。
  func testLaunchPruneRunsOnceWithoutNetworkAndWeakRegistryFailsClosed() throws {
    let adaptersDir = try harnessAdaptersFolder()

    // 1. adapters/ 不在時はディレクトリを作らず外部通信ゼロで完了。
    let emptyRuntime = HarnessRuntime.open(for: .absentOrEmpty)
    let emptyTask = try XCTUnwrap(emptyRuntime.pruneUnusedAdaptersOnLaunch())
    Support.awaitMainVoid { await emptyTask.value }
    emptyRuntime.finalizeForTermination()
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: adaptersDir.path),
      "adapters/ 不在時は起動時 prune でディレクトリを作成しない")

    // 2. 初回のみ旧世代を回収し、2 回目の呼出は nil を返して追加回収しない。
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

    // 3. hubRegistry 弱参照失効後は isKindInUse が安全側（true）に倒れ旧世代を削除しない。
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

    // 対の検証: 生存中 hubRegistry なら未使用 false となり同じ stale 世代を回収できる。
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

  /// 生存ハブ 0 件でも `HarnessAdapterManager.hasActiveTasks` が真なら `AppDelegate` が確認なしで
  /// `.terminateLater` に移行し、タスク回収後に `reply(true)` を 1 回だけ返し、終了時に両 DB ロックを解放する。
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
    defer { wc.finalizeHarnessForTermination() }

    let fetchTask = Task { @MainActor in
      _ = try? await wc.harnessAdapterManager.fetchRegistry()
    }
    defer { fetchTask.cancel() }
    pumpMain(
      until: { gate.hasEntered && wc.harnessAdapterManager.hasActiveTasks }, "adapterManager 開始")
    XCTAssertFalse(wc.hasAnyLiveHarnessEntries, "前提: 生存ハブは 0 件")
    XCTAssertTrue(wc.needsDeferredHarnessShutdown, "hasActiveTasks により遅延終了対象になる")

    let delegate = AppDelegate()
    var busyPrompts = 0
    var replies: [Bool] = []
    delegate.confirmUnsaved = { _, _ in true }
    delegate.hasTerminalProcessForQuit = { false }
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
    XCTAssertFalse(wc.needsDeferredHarnessShutdown)

    wc.finalizeHarnessForTermination()
    let reopenedConv = HarnessConversationStore.open(pruneOnOpen: false)
    defer { reopenedConv.close() }
    let reopenedConfig = HarnessConfigStore.open()
    defer { reopenedConfig.close() }
    XCTAssertTrue(reopenedConv.isAvailable, "終了時に会話 DB の排他ロックが解放される")
    XCTAssertTrue(reopenedConfig.isAvailable, "終了時に設定 DB の排他ロックが解放される")
  }

  /// ハーネスタブ 0 枚の workspace 削除でも `harnessConfigStore` の当該 workspace 設定行が回収され、
  /// 他 workspace と global は維持され、削除拒否時は消えず、DB 利用不可でも workspace 削除自体は完走する。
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
    defer { wc.finalizeHarnessForTermination() }

    let dropId = wc.workspaces[1].id
    let keepId = wc.workspaces[2].id
    let assignment = [HarnessFallbackCandidate(kind: .codex, model: "gpt-5.4")]
    try wc.harnessConfigStore.setRoleFallbackPriority(assignment, for: "reviewer", scope: .global)
    try wc.harnessConfigStore.setRoleFallbackPriority(
      assignment, for: "reviewer", scope: .workspace(dropId))
    try wc.harnessConfigStore.setRoleFallbackPriority(
      assignment, for: "reviewer", scope: .workspace(keepId))
    try wc.harnessConfigStore.setInstruction("global-rule", scope: .global)
    try wc.harnessConfigStore.setInstruction("drop-rule", scope: .workspace(dropId))
    try wc.harnessConfigStore.setInstruction("keep-rule", scope: .workspace(keepId))

    // ハーネスタブ 0 枚の workspace 削除で当該 workspace 設定だけ回収される。
    wc.closeWorkspace(1, origin: .controlAPI)
    XCTAssertNil(wc.harnessConfigStore.snapshot().fallback.workspaceRoleChains[dropId]?["reviewer"])
    XCTAssertNil(wc.harnessConfigStore.instruction(scope: .workspace(dropId)))
    XCTAssertEqual(
      wc.harnessConfigStore.snapshot().fallback.workspaceRoleChains[keepId]?["reviewer"], assignment
    )
    XCTAssertEqual(wc.harnessConfigStore.instruction(scope: .workspace(keepId)), "keep-rule")
    XCTAssertEqual(
      wc.harnessConfigStore.snapshot().fallback.globalRoleChains["reviewer"], assignment)
    XCTAssertEqual(wc.harnessConfigStore.instruction(scope: .global), "global-rule")

    // 削除が拒否される場合（範囲外・Home workspace・最後の通常 workspace）は設定が誤回収されない。
    try assertRemovalBlockerPreservesWorkspaceConfig(in: wc, assignment: assignment)

    // DB 利用不可でも workspace 削除自体は失敗しない。
    _ = wc.createWorkspace(name: "extra", rootPath: dirB.path)
    wc.harnessConfigStore.close()
    XCTAssertFalse(wc.harnessConfigStore.isAvailable)
    let countBefore = wc.workspaces.count
    wc.closeWorkspace(wc.workspaces.count - 1, origin: .controlAPI)
    XCTAssertEqual(wc.workspaces.count, countBefore - 1, "config DB 不達でも workspace 削除は完走する")
  }
}

extension HarnessRuntimeAndTerminationTests {
  /// 会話 DB または設定 DB の排他ロックを取得できない後発 `HarnessRuntime` では、
  /// `pruneUnusedAdaptersOnLaunch()` が `nil` を返して旧世代・`.staging` に一切触れない。
  func testLaunchPruneFailsClosedWhenEitherDatabaseLockIsUnavailable() throws {
    let adaptersDir = try harnessAdaptersFolder()
    try AdapterSupport.seedManagedBinary(
      in: adaptersDir, seed: .init(kind: .claude, version: "1.0.0"))
    let staleGen = adaptersDir.appendingPathComponent(
      "claude/versions/\(UUID().uuidString)", isDirectory: true)
    let stagingEntry = adaptersDir.appendingPathComponent(
      ".staging/claude-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: staleGen, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: stagingEntry, withIntermediateDirectories: true)

    // 1. 会話 DB ロック競合時は nil を返し、旧世代・.staging に触れない。
    do {
      let convBlocker = HarnessConversationStore.open(pruneOnOpen: false)
      defer { convBlocker.close() }
      let runtime = HarnessRuntime.open(for: .absentOrEmpty)
      defer { runtime.finalizeForTermination() }
      XCTAssertFalse(runtime.conversationStore.isAvailable, "前提: 会話 DB ロック取得不可")
      XCTAssertNil(runtime.pruneUnusedAdaptersOnLaunch(), "会話 DB 不達時は起動時 prune しない")
      XCTAssertTrue(FileManager.default.fileExists(atPath: staleGen.path))
      XCTAssertTrue(FileManager.default.fileExists(atPath: stagingEntry.path))
    }

    // 2. 設定 DB ロック競合時も nil を返し、旧世代・.staging に触れない。
    do {
      let configBlocker = HarnessConfigStore.open()
      defer { configBlocker.close() }
      let runtime = HarnessRuntime.open(for: .absentOrEmpty)
      defer { runtime.finalizeForTermination() }
      XCTAssertFalse(runtime.configStore.isAvailable, "前提: 設定 DB ロック取得不可")
      XCTAssertNil(runtime.pruneUnusedAdaptersOnLaunch(), "設定 DB 不達時は起動時 prune しない")
      XCTAssertTrue(FileManager.default.fileExists(atPath: staleGen.path))
      XCTAssertTrue(FileManager.default.fileExists(atPath: stagingEntry.path))
    }

    // 対の検証: 両 DB ロック取得可能なら起動時 prune が完走し旧世代・.staging とも回収される。
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer { runtime.finalizeForTermination() }
    let task = try XCTUnwrap(runtime.pruneUnusedAdaptersOnLaunch())
    Support.awaitMainVoid { await task.value }
    XCTAssertFalse(FileManager.default.fileExists(atPath: staleGen.path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: stagingEntry.path))
  }

  /// `.terminateLater` を経ない `finalizeForTermination()` でも、`adapterManager` の進行中タスクへ
  /// 同期キャンセルが伝播する。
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

  /// `beginTerminationGuard()` を経由せずに `pruneUnusedAdaptersOnLaunch()` 直後の同一ターンで
  /// `beginShutdownAll()` を呼んだ場合でも、起動時回収タスクが同期キャンセルされ旧世代を削除しない。
  func testBeginShutdownAllCancelsLaunchPruneSynchronouslyWithoutTerminationGuard() throws {
    let adaptersDir = try harnessAdaptersFolder()
    try AdapterSupport.seedManagedBinary(
      in: adaptersDir, seed: .init(kind: .claude, version: "1.0.0"))
    let staleGen = adaptersDir.appendingPathComponent(
      "claude/versions/\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: staleGen, withIntermediateDirectories: true)

    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer { runtime.finalizeForTermination() }

    let pruneTask = try XCTUnwrap(runtime.pruneUnusedAdaptersOnLaunch())
    let shutdownTask = runtime.beginShutdownAll()
    XCTAssertTrue(
      pruneTask.isCancelled, "beginShutdownAll は起動時回収タスクを同期キャンセルする")

    Support.awaitMainVoid {
      await pruneTask.value
      await shutdownTask.value
    }
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: staleGen.path),
      "同期キャンセルされた起動時回収は旧世代を削除しない")
  }

  /// 会話 DB または設定 DB の排他ロックを取得できない後発 `HarnessRuntime` では、
  /// `canMutateAdapters == false` となり `install`・`update`・`uninstall`・`pruneUnusedGenerations`
  /// がすべて `.mutationUnavailable` / スキップで fail-closed され既存世代・`.staging` を破壊しない。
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

    // 対の検証: 両 DB ロック取得可能なら canMutateAdapters == true。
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
