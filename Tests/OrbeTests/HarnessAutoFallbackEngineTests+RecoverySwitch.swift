import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAutoFallbackEngineTests {
  func testRecoveryRegistersHandoffBeforeConcurrentApprovalElevation() throws {
    let launch = AsyncGate()
    let hub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(
          kind: .codex, model: "fake-small", approvalPolicy: .ask,
          launcher: { kind in
            if kind == .claude { _ = await launch.wait() }
            return try await Support.fakeLauncher()(kind)
          }))
    }
    defer {
      launch.release()
      Support.shutdown(hub)
    }
    let world = HarnessFallbackWorld(chain: [Support.fake(.claude), Support.fake(.codex)])
    world.install(on: hub)
    hub.submitHuman(
      try Support.toolLine("Agent", ["cli": "codex", "prompt": "!permission child"]))
    _ = try Support.waitForPermission(in: hub, title: "child", sessionId: "s2")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    let child = try XCTUnwrap(hub.sessionById["s2"])
    let original = try XCTUnwrap(hub.rootSession.connection)
    world.exhaust(.claude)
    world.exhaust(.codex)
    hub.submitHuman("!say 回復後")
    pumpMain(until: { Probe.isWaitingRecovery(hub) }, "親の回復待ち")

    var submitted = false
    var result: HarnessSetApprovalPolicyResult?
    hub.fallbackLaunchContextProvider = { [weak hub] in
      if let hub, hub.rootSession.recoveryWait?.isProbing == true, !submitted {
        submitted = true
        Task { @MainActor in
          XCTAssertTrue(hub.rootSession.isReplacingConnection)
          result = await hub.setApprovalPolicy(.never)
        }
      }
      return world.context
    }
    world.recover(.claude)
    hub.handleFallbackPolicyChange(.usage(.claude))
    pumpMain(until: { launch.hasEntered && result != nil }, "引き継ぎと承認切替の競合")
    guard case .rejected = result else { return XCTFail("引き継ぎ中の承認切替を拒否する") }
    XCTAssertTrue(hub.rootSession.connection === original)
    XCTAssertEqual(original.confirmedApprovalMode, "workspace-write")
    launch.release()
    Support.waitForOutcomes(in: hub, atLeast: 2)
    XCTAssertEqual(Probe.handoffs(hub).map(\.toKind), [.claude])
    XCTAssertEqual(hub.approvalPolicy, .ask)
    XCTAssertEqual(hub.rootSession.connection?.confirmedApprovalMode, "default")
    XCTAssertEqual(child.connection?.confirmedApprovalMode, "workspace-write")
    XCTAssertEqual(child.appliedApprovalRevision, hub.approvalPolicyRevision)
  }

  func testDeliveredTurnContinuesWithAgyAfterStaleClaudeLaunchFailure() throws {
    let launch = AsyncGate()
    var attempts: [HarnessAgentKind] = []
    let (hub, _) = try startHub(
      kind: .codex, chain: [Support.fake(.codex), Support.fake(.claude), Support.fake(.agy)],
      launcher: { kind in
        attempts.append(kind)
        if kind == .claude {
          _ = await launch.wait()
          throw HarnessAdapterError.adapterNotInstalled(kind)
        }
        return try await Support.fakeLauncher()(kind)
      })
    defer {
      launch.release()
      Support.shutdown(hub)
    }
    hub.submitHuman("!prompt-error-on codex/fake-small -32003 {}\n!say 引き継ぎ後")
    pumpMain(until: { launch.hasEntered }, "上限到達後の Claude 起動")
    XCTAssertFalse(Probe.isWaitingRecovery(hub))
    hub.handleFallbackPolicyChange(.adapterConfiguration([.claude]))
    launch.release()
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertEqual(attempts, [.codex, .claude, .agy])
    XCTAssertEqual(Probe.handoffs(hub).map(\.toKind), [.agy])
    XCTAssertEqual(Probe.deliveredCount(hub), 1)
    XCTAssertTrue(Support.messages(in: hub, sessionId: "s1").contains("引き継ぎ後"))
    guard case .completed = Probe.outcomes(hub).last else { return XCTFail("同じターンを完了する") }
  }

  func testInterruptedTimerRetriesAlreadyLaunchableUntriedCodex() throws {
    try assertUntriedCodexResumesAfterAdapterChanges(count: 1)
  }

  func testRepeatedAdapterChangesDuringTimerPreserveUntriedCodex() throws {
    try assertUntriedCodexResumesAfterAdapterChanges(count: 2)
  }

  func testInterruptedUsageProbeKeepsInitialCodexFailureUntilTimer() throws {
    try assertUntriedCodexResumesAfterAdapterChanges(count: 1, fromUsage: true)
  }

  private func assertUntriedCodexResumesAfterAdapterChanges(
    count: Int, fromUsage: Bool = false
  ) throws {
    let launches = (0..<count).map { _ in AsyncGate() }
    var nextLaunch = launches.makeIterator()
    var attempts: [HarnessAgentKind] = []
    let codex = Support.fake(.codex)
    let (hub, world) = try startHub(
      kind: .agy, chain: [Support.fake(.claude), codex, Support.fake(.agy)],
      launcher: { kind in
        if kind != .agy { attempts.append(kind) }
        if kind == .codex, attempts.count == 1 {
          throw HarnessAdapterError.adapterNotInstalled(kind)
        }
        if kind == .claude, let launch = nextLaunch.next() { _ = await launch.wait() }
        return try await Support.fakeLauncher()(kind)
      })
    defer {
      for launch in launches { launch.release() }
      Support.shutdown(hub)
    }
    hub.submitHuman("!say 初回")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    world.exhaust(.agy)
    world.exhaust(.claude)
    hub.submitHuman("!say 待機")
    pumpMain(until: { Probe.isWaitingRecovery(hub) }, "Codex 起動失敗後の回復待ち")
    XCTAssertEqual(hub.rootSession.recoveryWait?.baselineUsable[codex.key], true)
    XCTAssertEqual(hub.rootSession.recoveryWait?.excludedUntilTimer, [codex.key])
    world.recover(.claude)
    if fromUsage {
      hub.handleFallbackPolicyChange(.usage(.claude))
    } else {
      world.fireLatestTimer()
    }
    for (index, launch) in launches.enumerated() {
      pumpMain(until: { launch.hasEntered }, "回復確認での Claude 起動")
      if index == count - 1 { world.availableAdapters = [.codex, .agy] }
      hub.handleFallbackPolicyChange(.adapterConfiguration([.claude]))
      XCTAssertTrue(launch.wasCancelled)
      launch.release()
    }
    pumpMain(until: { hub.rootSession.pumpTask == nil }, "回復確認中断後の再評価")
    if fromUsage {
      XCTAssertEqual(attempts, [.codex, .claude])
      XCTAssertEqual(hub.rootSession.recoveryWait?.excludedUntilTimer, [codex.key])
      XCTAssertEqual(world.pendingTimers.count, 1)
      world.fireLatestTimer()
      pumpMain(until: { hub.rootSession.pumpTask == nil }, "定期確認での Codex 再試行")
    }
    XCTAssertEqual(attempts, [.codex] + Array(repeating: .claude, count: count) + [.codex])
    XCTAssertEqual(Probe.handoffs(hub).map(\.toKind), [.codex])
    XCTAssertEqual(Probe.outcomes(hub).count, 2)
    XCTAssertEqual(world.refreshRequests.count, 1)
    XCTAssertTrue(world.pendingTimers.isEmpty)
  }

  func testDormantClaudeChildCancelsLaunchingAdapterOnConfigurationChange() throws {
    try assertDormantChildRestartsClaude(returnsLaunchError: false)
  }

  func testDormantChildRejectsApprovalChangeDuringRecoveryConnection() throws {
    let launch = AsyncGate()
    let provider = StubHarnessContextProvider()
    provider.registerAgent(.init(identity: .init(name: "worker", source: .user)))
    let script = try makeClaudeDefaultQuotaScript()
    let reset = iso8601String(HarnessFallbackFixtures.now.addingTimeInterval(900))
    var launches = 0
    let hub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(
          kind: .codex, model: "fake-small", approvalPolicy: .auto,
          launcher: { kind in
            guard kind == .claude else { return try await Support.fakeLauncher()(kind) }
            launches += 1
            if launches == 2 { _ = await launch.wait() }
            return HarnessAdapterCommand(executable: script, arguments: ["Opus 4.6", reset, "10"])
          }, contextProvider: provider))
    }
    defer {
      launch.release()
      Support.shutdown(hub)
    }
    let world = HarnessFallbackWorld(chain: [Support.fake(.claude, "default")])
    world.install(on: hub)
    let child = try startDormantClaudeChild(in: hub)
    let revision = hub.approvalPolicyRevision
    var appliedMode: String?
    _ = hub.addObserver { [weak child] _ in
      if let connection = child?.connection { appliedMode = connection.confirmedApprovalMode }
    }
    world.exhaust(.claude)
    hub.submitHuman(try Support.toolLine("Agent", ["resume": "s2", "prompt": "再開"]))
    pumpMain(until: { Probe.isWaitingRecovery(hub, "s2") }, "休止中の子の回復待ち")
    world.recover(.claude)
    world.fireLatestTimer()
    pumpMain(until: { launch.hasEntered }, "再接続の起動保留")
    XCTAssertFalse(child.isReplacingConnection)
    XCTAssertNotNil(child.connectTask)
    let result = try Support.awaitMain { await hub.setApprovalPolicy(.never) }
    guard case .rejected = result else { return XCTFail("再接続中に承認変更が受理されました。") }
    XCTAssertEqual(hub.approvalPolicyRevision, revision)
    launch.release()
    Support.waitForOutcomes(in: hub, sessionId: "s2", atLeast: 2)
    XCTAssertEqual(hub.approvalPolicy, .auto)
    XCTAssertEqual(hub.approvalPolicyRevision, revision)
    XCTAssertEqual(child.appliedApprovalRevision, revision)
    XCTAssertEqual(appliedMode, "auto")
    XCTAssertEqual(Probe.deliveredCount(hub, "s2"), 2)
  }

  func testDormantClaudeChildRetriesNewConfigurationBeforeAgyAfterLaunchError() throws {
    try assertDormantChildRestartsClaude(returnsLaunchError: true)
  }

  private func assertDormantChildRestartsClaude(returnsLaunchError: Bool) throws {
    let provider = StubHarnessContextProvider()
    provider.registerAgent(.init(identity: .init(name: "worker", source: .user)))
    let script = try makeClaudeDefaultQuotaScript()
    let reset = iso8601String(HarnessFallbackFixtures.now.addingTimeInterval(900))
    let launch = AsyncGate()
    var attempts: [HarnessAgentKind] = []
    let hub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(
          kind: .codex, model: "fake-small",
          launcher: { kind in
            if kind != .codex { attempts.append(kind) }
            guard kind == .claude else { return try await Support.fakeLauncher()(kind) }
            if attempts.count == 2 {
              _ = await launch.wait(resumeOnCancel: !returnsLaunchError)
              if returnsLaunchError { throw HarnessAdapterError.adapterNotInstalled(kind) }
              try Task.checkCancellation()
            }
            let name = attempts.count == 1 ? "Sonnet 4.6" : "Opus 4.6"
            return HarnessAdapterCommand(executable: script, arguments: [name, reset, "10"])
          }, contextProvider: provider))
    }
    defer {
      launch.release()
      Support.shutdown(hub)
    }
    let world = HarnessFallbackWorld(chain: [Support.fake(.claude, "default"), Support.fake(.agy)])
    world.install(on: hub)
    let child = try startDormantClaudeChild(in: hub)
    world.exhaust(.claude)
    world.exhaust(.agy)
    hub.submitHuman(try Support.toolLine("Agent", ["resume": "s2", "prompt": "再開"]))
    pumpMain(until: { Probe.isWaitingRecovery(hub, "s2") }, "休止中の子の回復待ち")
    world.recover(.claude)
    world.recover(.agy)
    world.fireLatestTimer()
    pumpMain(until: { launch.hasEntered }, "子の再接続開始")
    XCTAssertNotNil(child.connectTask)
    XCTAssertEqual(hub.approvalPolicySwitchBlocker, .modelSwitching)
    hub.handleFallbackPolicyChange(.adapterConfiguration([.claude]))
    XCTAssertTrue(launch.wasCancelled)
    launch.release()
    Support.waitForOutcomes(in: hub, sessionId: "s2", atLeast: 2)
    XCTAssertEqual(attempts, [.claude, .claude, .claude])
    XCTAssertEqual(child.latestModelChoice, claudeDefaultChoice("Opus 4.6"))
    XCTAssertEqual(Probe.deliveredCount(hub, "s2"), 2)
    XCTAssertTrue(Probe.handoffs(hub, "s2").isEmpty)
    XCTAssertTrue(world.pendingTimers.isEmpty)
  }
}
