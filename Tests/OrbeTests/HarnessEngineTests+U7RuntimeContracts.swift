import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessEngineTests {
  private typealias Support = HarnessEngineTestSupport
  private typealias AdapterSupport = HarnessAdapterTestSupport

  func testIsKindInUseProtectsAdaptersAcrossStartCancelChildAndOrphanedHubs() throws {
    let adaptersDir = try harnessAdaptersFolder()
    let registry = HarnessHubRegistry()
    defer { Support.shutdownAll(registry) }
    let manager = AdapterSupport.makeTestAdapterManager(
      transport: StubHarnessAdapterHTTPTransport(),
      isKindInUse: { [weak registry] kind in registry?.isKindInUse(kind) ?? true })

    try verifyInUseBeforeCommandResolutionProtectsAdapter(
      kind: .claude, adaptersDir: adaptersDir, registry: registry, manager: manager)
    try verifyUnconnectedChildStoppingSessionsProtectsAdapter(
      adaptersDir: adaptersDir, registry: registry, manager: manager)
    try verifyOrphanedStoppingHubTrackedInIsKindInUseAndShutdownAll(registry: registry)
  }

  func testConcurrentSessionStopCoalescesUntilProcessReaped() throws {
    let dir = TestScratch.caseDir
    let termFlag = dir.appendingPathComponent("stop-term").path
    let allowExit = dir.appendingPathComponent("stop-allow").path
    let pidPath = dir.appendingPathComponent("stop.pid").path
    defer { FileManager.default.createFile(atPath: allowExit, contents: Data()) }

    let script = try Self.makeTimedGatedACPScript(
      named: "stop_coalesce.py", termFlag: termFlag, allowExit: allowExit, pidFile: pidPath)
    let longKill = HarnessProcess.Timing(killGrace: 30, drainGrace: 0.2, exitWaitGrace: 1)
    let registry = HarnessHubRegistry()
    defer { Support.shutdownAll(registry) }

    let hub = try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(
          launcher: { _ in
            .init(executable: script, arguments: [], environment: ["PATH": "/usr/bin:/bin"])
          },
          processTiming: longKill, cancelGrace: 0))
    }
    let pid = try HarnessTestSupport.waitForPid(atPath: pidPath)
    defer { _ = kill(pid, SIGKILL) }

    var firstDone = false
    var secondDone = false
    let session = hub.rootSession
    let task1 = Task { @MainActor in
      await session.stop(cancelGrace: 0)
      firstDone = true
    }
    let task2 = Task { @MainActor in
      await session.stop(cancelGrace: 0)
      secondDone = true
    }
    defer {
      task1.cancel()
      task2.cancel()
    }

    pumpMain(until: { FileManager.default.fileExists(atPath: termFlag) }, "SIGTERM 到達")
    nextTurn()
    XCTAssertFalse(firstDone, "回収完了前に 1 本目の stop() が戻らない")
    XCTAssertFalse(secondDone, "並行 2 本目の stop() も合流して回収完了前に戻らない")
    XCTAssertTrue(session.isAdapterInUse, "closingConnection 待機中は isAdapterInUse == true")

    FileManager.default.createFile(atPath: allowExit, contents: Data())
    pumpMain(until: { firstDone && secondDone }, "両方の stop() が回収完了で復帰")
    XCTAssertTrue(HarnessTestSupport.waitForProcessExit(pid))
    XCTAssertFalse(session.isAdapterInUse, "回収完了後に isAdapterInUse == false へ戻る")
  }

  func testWaitForStoppingIfNeededWaitsAndRespectsCancellationWhileKeepingRejectContract() throws {
    let dir = TestScratch.caseDir
    let termFlag = dir.appendingPathComponent("wait-term").path
    let allowExit = dir.appendingPathComponent("wait-allow").path
    defer { FileManager.default.createFile(atPath: allowExit, contents: Data()) }

    let script = try Self.makeTimedGatedACPScript(
      named: "wait_stop.py", termFlag: termFlag, allowExit: allowExit)
    let longKill = HarnessProcess.Timing(killGrace: 30, drainGrace: 0.2, exitWaitGrace: 1)
    let store = HarnessConversationStore.open(pruneOnOpen: false)
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { Support.shutdownAll(registry) }

    let hub = try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(
          launcher: { _ in
            .init(executable: script, arguments: [], environment: ["PATH": "/usr/bin:/bin"])
          },
          store: store, processTiming: longKill))
    }
    hub.submitHuman("save conversation")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    let convId = hub.conversationId

    _ = registry.beginShutdown(
      conversationId: convId,
      closure: HarnessConversationClosure(origin: .gesture, title: "停止中"))
    pumpMain(until: { FileManager.default.fileExists(atPath: termFlag) }, ".stopping 移行")

    assertStoppingRejectsDirectOpen(registry: registry, conversationId: convId, store: store)

    try assertWaitForStoppingCancelsDuringWait(registry: registry, conversationId: convId)

    let resumedResult = LockedBox<Result<HarnessHub, Error>?>(nil)
    let resumeTask = Task { @MainActor in
      do {
        try await registry.waitForStoppingIfNeeded(conversationId: convId.lowercased())
        let reopened = try await registry.openResumed(
          conversationId: convId, options: Support.makeResumeOptions(store: store))
        resumedResult.set(.success(reopened))
      } catch {
        resumedResult.set(.failure(error))
      }
    }
    defer { resumeTask.cancel() }
    nextTurn()
    XCTAssertNil(resumedResult.get(), "停止完了前は待機を維持する")

    FileManager.default.createFile(atPath: allowExit, contents: Data())
    pumpMain(until: { resumedResult.get() != nil }, "停止完了後の再開成功")
    let reopened = try XCTUnwrap(resumedResult.get()).get()
    XCTAssertEqual(reopened.conversationId, convId)
  }

  private func seedStaleGeneration(for kind: HarnessAgentKind, in adaptersDir: URL) throws -> URL {
    try AdapterSupport.seedManagedBinary(in: adaptersDir, seed: .init(kind: kind, version: "1.0.0"))
    let stale = adaptersDir.appendingPathComponent(
      "\(kind.rawValue)/versions/\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: stale, withIntermediateDirectories: true)
    return stale
  }

  private func verifyInUseBeforeCommandResolutionProtectsAdapter(
    kind: HarnessAgentKind,
    adaptersDir: URL,
    registry: HarnessHubRegistry,
    manager: HarnessAdapterManager
  ) throws {
    let dir = TestScratch.caseDir
    let initRelease = dir.appendingPathComponent("parent-init-release").path
    let termFlag = dir.appendingPathComponent("parent-term").path
    let allowExit = dir.appendingPathComponent("parent-allow").path
    let script = try Self.makeTimedGatedACPScript(
      named: "parent_inuse_gate.py", termFlag: termFlag, allowExit: allowExit,
      holdInitializeUntil: initRelease)
    defer {
      FileManager.default.createFile(atPath: initRelease, contents: Data())
      FileManager.default.createFile(atPath: allowExit, contents: Data())
    }

    let stale = try seedStaleGeneration(for: kind, in: adaptersDir)
    var seenInLauncher = false
    var inUseAtLauncher = false
    let openTask = Task { @MainActor in
      try await registry.openNew(
        Support.makeOptions(
          kind: kind,
          launcher: { resolved in
            seenInLauncher = true
            inUseAtLauncher = registry.isKindInUse(resolved)
            return .init(executable: script, arguments: [], environment: ["PATH": "/usr/bin:/bin"])
          }))
    }
    defer { openTask.cancel() }

    pumpMain(until: { seenInLauncher }, "adapterLauncher 呼出")
    XCTAssertTrue(inUseAtLauncher, "起動コマンドの解決を始めた時点で isKindInUse == true")
    XCTAssertTrue(registry.isKindInUse(kind), "ハンドシェイク待機中（.starting）も true")

    Support.awaitMainVoid { await manager.pruneUnusedGenerations(for: [kind]) }
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: stale.path),
      "起動中（.starting）の種別は prune で旧世代を削除しない")

    FileManager.default.createFile(atPath: initRelease, contents: Data())
    FileManager.default.createFile(atPath: allowExit, contents: Data())
    let hub = try Support.awaitMain { try await openTask.value }
    Support.awaitMainVoid { await registry.shutdown(conversationId: hub.conversationId) }
    XCTAssertFalse(registry.isKindInUse(kind), "停止完了後に false へ戻る")
    Support.awaitMainVoid { await manager.pruneUnusedGenerations(for: [kind]) }
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: stale.path),
      "停止完了後は旧世代を回収できる")
  }

  private func verifyUnconnectedChildStoppingSessionsProtectsAdapter(
    adaptersDir: URL,
    registry: HarnessHubRegistry,
    manager: HarnessAdapterManager
  ) throws {
    let dir = TestScratch.caseDir
    let holdChildInit = dir.appendingPathComponent("child-hold-init").path
    let childTerm = dir.appendingPathComponent("child-term").path
    let childAllow = dir.appendingPathComponent("child-allow").path
    let childPidPath = dir.appendingPathComponent("child.pid").path
    let childGateScript = try Self.makeTimedGatedACPScript(
      named: "child_inuse_gate.py", termFlag: childTerm, allowExit: childAllow,
      pidFile: childPidPath, holdInitializeUntil: holdChildInit)
    defer {
      FileManager.default.createFile(atPath: holdChildInit, contents: Data())
      FileManager.default.createFile(atPath: childAllow, contents: Data())
    }

    let codexStale = try seedStaleGeneration(for: .codex, in: adaptersDir)
    let provider = StubHarnessContextProvider()
    provider.registerRole(
      HarnessRoleDefinition(
        identity: HarnessRoleIdentity(name: "helper", source: .user),
        instructions: "help"))
    let longKill = HarnessProcess.Timing(killGrace: 30, drainGrace: 0.2, exitWaitGrace: 1)

    let hub = try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(
          kind: .claude,
          launcher: { kind in
            if kind == .codex {
              return .init(
                executable: childGateScript, arguments: [], environment: ["PATH": "/usr/bin:/bin"])
            }
            return try await Support.fakeLauncher()(kind)
          },
          contextProvider: provider, processTiming: longKill, cancelGrace: 0))
    }
    defer { Support.awaitMainVoid { await registry.shutdown(conversationId: hub.conversationId) } }

    Support.assignRoles(hub, ["helper": Support.fake(.codex)])

    hub.submitHuman(try Support.toolLine("Agent", ["role": "helper", "prompt": "work"]))
    let childPid = try HarnessTestSupport.waitForPid(atPath: childPidPath)
    defer { _ = kill(childPid, SIGKILL) }
    pumpMain(until: { hub.sessionSnapshot(id: "s2")?.state == .connecting }, "子 .connecting 到達")
    XCTAssertTrue(registry.isKindInUse(.claude), "親種別が使用中")
    XCTAssertTrue(registry.isKindInUse(.codex), "子種別（.connecting）が使用中")
    XCTAssertFalse(registry.isKindInUse(.agy), "無関係な種別は未使用")

    _ = hub.interrupt()
    pumpMain(until: { FileManager.default.fileExists(atPath: childTerm) }, "子への SIGTERM 到達")
    XCTAssertTrue(
      registry.isKindInUse(.codex),
      "未接続子の中断後も stoppingSessions の回収完了まで isKindInUse == true")
    Support.awaitMainVoid { await manager.pruneUnusedGenerations(for: [.codex]) }
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: codexStale.path),
      "子停止待機中も codex の旧世代を保護する")

    FileManager.default.createFile(atPath: childAllow, contents: Data())
    pumpMain(until: { !registry.isKindInUse(.codex) }, "子回収完了で codex 未使用へ復帰")
    XCTAssertTrue(HarnessTestSupport.waitForProcessExit(childPid))
    Support.awaitMainVoid { await manager.pruneUnusedGenerations(for: [.codex]) }
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: codexStale.path),
      "子回収完了後は codex 旧世代を回収できる")
  }

  private func verifyOrphanedStoppingHubTrackedInIsKindInUseAndShutdownAll(
    registry: HarnessHubRegistry
  ) throws {
    let dir = TestScratch.caseDir
    let orphanTerm = dir.appendingPathComponent("orphan-term").path
    let orphanAllow = dir.appendingPathComponent("orphan-allow").path
    defer { FileManager.default.createFile(atPath: orphanAllow, contents: Data()) }
    let orphanScript = try Self.makeTimedGatedACPScript(
      named: "orphan_gate.py", termFlag: orphanTerm, allowExit: orphanAllow)
    let longKill = HarnessProcess.Timing(killGrace: 30, drainGrace: 0.2, exitWaitGrace: 1)

    let orphan = try HarnessHub.makeNew(
      Support.makeOptions(
        kind: .agy,
        launcher: { _ in
          .init(executable: orphanScript, arguments: [], environment: ["PATH": "/usr/bin:/bin"])
        },
        processTiming: longKill, cancelGrace: 0))
    try Support.awaitMain { try await orphan.startRootSession() }

    let orphanWait = registry.beginShutdown(hub: orphan)
    XCTAssertNotNil(orphanWait)
    pumpMain(until: { FileManager.default.fileExists(atPath: orphanTerm) }, "孤立ハブへ SIGTERM")
    XCTAssertTrue(registry.hasAnyLiveEntries, "孤立ハブ回収中は hasAnyLiveEntries == true")
    XCTAssertTrue(registry.isKindInUse(.agy), "孤立ハブの種別も isKindInUse == true")

    var shutdownAllDone = false
    let allTask = Task { @MainActor in
      await registry.shutdownAll()
      shutdownAllDone = true
    }
    defer { allTask.cancel() }
    nextTurn()
    XCTAssertFalse(shutdownAllDone, "beginShutdownAll は孤立ハブの回収完了まで待機する")

    FileManager.default.createFile(atPath: orphanAllow, contents: Data())
    pumpMain(until: { shutdownAllDone }, "孤立ハブ回収で shutdownAll 完了")
    XCTAssertFalse(registry.hasAnyLiveEntries)
    XCTAssertFalse(registry.isKindInUse(.agy))

    XCTAssertTrue(orphan.isShutdownComplete)
    XCTAssertNil(registry.beginShutdown(hub: orphan), "停止完了済みハブは nil を返す")
    XCTAssertFalse(registry.hasAnyLiveEntries, "停止完了済みハブを孤立停止追跡へ再登録しない")
    XCTAssertFalse(registry.isKindInUse(.agy))
  }

  private func assertWaitForStoppingCancelsDuringWait(
    registry: HarnessHubRegistry,
    conversationId: String
  ) throws {
    let cancelledResult = LockedBox<Result<Void, Error>?>(nil)
    var enteredWait = false
    let cancelTask = Task { @MainActor in
      enteredWait = true
      do {
        try await registry.waitForStoppingIfNeeded(conversationId: conversationId.lowercased())
        cancelledResult.set(.success(()))
      } catch {
        cancelledResult.set(.failure(error))
      }
    }
    pumpMain(until: { enteredWait }, "waitForStoppingIfNeeded が待機入り")
    nextTurn()
    XCTAssertNil(cancelledResult.get(), "前提: StoppingWaiter で .stopping 完了を待機中")
    cancelTask.cancel()
    pumpMain(until: { cancelledResult.get() != nil }, "待機中キャンセルで onCancel から即復帰")
    XCTAssertThrowsError(try XCTUnwrap(cancelledResult.get()).get()) {
      XCTAssertTrue($0 is CancellationError, "CancellationError で抜ける: \($0)")
    }
    XCTAssertTrue(registry.hasAnyLiveEntries, "待機キャンセルは裏の停止タスクを中断しない")
  }

  private func assertStoppingRejectsDirectOpen(
    registry: HarnessHubRegistry,
    conversationId: String,
    store: HarnessConversationStore
  ) {
    XCTAssertThrowsError(
      try Support.awaitMain {
        try await registry.openResumed(
          conversationId: conversationId, options: Support.makeResumeOptions(store: store))
      }
    ) { XCTAssertEqual($0 as? HarnessHubError, .conversationAlreadyOpen(conversationId)) }
    XCTAssertThrowsError(
      try Support.awaitMain {
        try await registry.openNew(
          Support.makeOptions(conversationId: conversationId, store: store))
      }
    ) { XCTAssertEqual($0 as? HarnessHubError, .conversationAlreadyOpen(conversationId)) }
  }
}
