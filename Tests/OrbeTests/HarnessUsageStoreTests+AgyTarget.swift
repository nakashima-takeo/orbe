import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessUsageStoreTests {
  func testAgyVerificationsIgnorePATHOnlyForResolvedExecutables() throws {
    let bin = TestScratch.caseDir.appendingPathComponent("bin")
    try HarnessAdapterTestSupport.makeExecutable(in: bin, name: "agy")
    let resolver = HarnessAdapterResolver(adaptersFolder: { nil })
    let workspace = UUID()
    let commands: [String?] = [nil, "agy acp"]
    for custom in commands {
      let provider = StubHarnessUsageProvider(resumeOnCancel: false)
      let store = makeStore(provider)
      func verification(_ suffix: String) throws -> Task<HarnessAgyExhaustionVerification, Never> {
        let adapter = try resolver.resolveCommand(
          for: .agy, customCommand: custom, path: "\(bin.path):/\(suffix)")
        provider.agyAdapters.set([custom: adapter])
        let usage = try XCTUnwrap(HarnessAgyUsageCommand(adapterCommand: adapter))
        return Task { @MainActor in
          await store.verifyAgyQuotaExhaustion(forModel: nil, workspaceId: workspace, usage: usage)
        }
      }
      let gate = AsyncGate()
      provider.gates.set([gate])
      defer { gate.release() }
      let first = try verification("a")
      pumpMain(until: { gate.hasEntered })
      let limit = pool("gemini", used: 1)
      let exhausted = HarnessFallbackFixtures.verifiedAgyExhaustion(limit, querySerial: 2)
      provider.outcomes.set([.agy: .loaded(pools: [limit], overage: nil)])
      XCTAssertEqual(try value(verification("b")), exhausted)
      XCTAssertTrue(gate.wasCancelled)

      provider.outcomes.set([.agy: .loaded(pools: [pool("gemini", used: 0.1)], overage: nil)])
      gate.release()
      XCTAssertEqual(try value(first), exhausted)
      XCTAssertEqual(store.launchQuotas(agyCommand: custom)[.agy]?.pools, [limit])
      XCTAssertEqual(provider.callCount, 2)
    }
  }

  func testStandaloneAgyRefreshPreservesQuotaAndExpiryWhenTheExecutableReturns() throws {
    let outcomes: [HarnessUsageFetchOutcome] = [
      .loaded(pools: [pool("gemini", used: 0.1)], overage: nil), .failed,
    ]
    for outcome in outcomes {
      let provider = StubHarnessUsageProvider()
      let store = makeStore(provider)
      let limit = pool("gemini", used: 1)
      provider.outcomes.set([.agy: .loaded(pools: [limit], overage: nil)])
      finish(store.refresh(kinds: [.agy]))
      let confirmed = try XCTUnwrap(store.launchQuotas(agyCommand: nil)[.agy])

      uptime += 280
      wallClock += 280
      let gate = AsyncGate()
      defer { gate.release() }
      provider.gates.set([gate])
      provider.agyAdapters.set([nil: .init(executable: "/b/agy", arguments: ["acp"])])
      provider.outcomes.set([.agy: outcome])
      let refresh = try XCTUnwrap(store.refreshIfStale(kinds: [.agy]))
      pumpMain(until: { gate.hasEntered })
      provider.agyAdapters.set([nil: Self.agyAdapter])
      gate.release()
      finish(refresh)

      XCTAssertEqual(store.launchQuotas(agyCommand: nil)[.agy], confirmed)
      XCTAssertEqual(store.quota(for: .agy), confirmed)
      XCTAssertNil(store.refreshIfStale(kinds: [.agy]))
      uptime += 21
      finish(try XCTUnwrap(store.refreshIfStale(kinds: [.agy])))
      XCTAssertEqual(provider.callCount, 3)
    }
  }

  func testTurnEndCooldownUsesOnlyTheSameAgyCommandAndExecutable() throws {
    for sameCommand in [false, true] {
      let provider = StubHarnessUsageProvider()
      let store = makeStore(provider)
      let first = HarnessAdapterCommand(
        executable: "/first/agy", customAdapterCommand: "a acp",
        agyLaunch: .init(executable: nil, probePrefix: []))
      let other = sameCommand ? "a acp" : "b acp"
      let second = HarnessAdapterCommand(
        executable: "/second/agy", customAdapterCommand: other,
        agyLaunch: .init(executable: nil, probePrefix: []))
      store.customAdapterCommandProvider = { _ in "a acp" }
      provider.agyAdapters.set(["a acp": first])
      provider.outcomes.set([.agy: .loaded(pools: [pool("gemini", used: 0.1)], overage: nil)])
      finish(store.refresh(kinds: [.agy]))
      uptime += 80
      provider.agyAdapters.mutate { $0[other] = second }
      finish(store.refresh(kinds: [.agy], customAdapterCommands: [.agy: other]))
      uptime += 10
      provider.agyAdapters.mutate { $0["a acp"] = first }
      let limit = pool("gemini", used: 1)
      provider.outcomes.set([.agy: .loaded(pools: [limit], overage: nil)])
      store.handleSignal(.turnCompleted(kind: .agy, isRoot: true, agyAdapterCommand: first))
      pumpMain(until: { !store.isAnyRefreshing })
      XCTAssertEqual(store.launchQuotas(agyCommand: "a acp")[.agy]?.pools, [limit])
      uptime += 59
      store.handleSignal(.turnCompleted(kind: .agy, isRoot: true, agyAdapterCommand: first))
      XCTAssertFalse(store.isAnyRefreshing)
      XCTAssertEqual(provider.calls.get().map(\.command), ["a acp", other, "a acp"])
    }
  }

  func testFailedTurnEndAttemptIsCooldownedOnlyForItsOwnAgyTarget() {
    let provider = StubHarnessUsageProvider()
    let store = makeStore(provider)
    provider.outcomes.set([.agy: .failed])
    let first = HarnessAdapterCommand(
      executable: "/first/agy", agyLaunch: .init(executable: nil, probePrefix: []))
    let second = HarnessAdapterCommand(
      executable: "/second/agy", agyLaunch: .init(executable: nil, probePrefix: []))
    for adapter in [first, second, first] {
      provider.agyAdapters.set([nil: adapter])
      store.handleSignal(.turnCompleted(kind: .agy, isRoot: true, agyAdapterCommand: adapter))
      pumpMain(until: { !store.isAnyRefreshing })
      uptime += 20
    }
    XCTAssertEqual(provider.callCount, 2)
    store.handleSignal(.turnCompleted(kind: .agy, isRoot: true, agyAdapterCommand: first))
    pumpMain(until: { !store.isAnyRefreshing })
    XCTAssertEqual(provider.callCount, 3)
  }

  func testTurnCompletedTargetsTheConnectedAgyAdapterAndSkipsWhenMissing() throws {
    let provider = StubHarnessUsageProvider()
    let store = makeStore(provider)
    let front = HarnessAdapterCommand(
      executable: "/front/agy", customAdapterCommand: "front acp",
      agyLaunch: .init(executable: nil, probePrefix: []))
    let connected = HarnessAdapterCommand(
      executable: "/old/agy", customAdapterCommand: "old acp",
      agyLaunch: .init(executable: nil, probePrefix: []))
    store.customAdapterCommandProvider = { _ in "front acp" }
    provider.agyAdapters.set(["front acp": front, "old acp": connected])
    let connectedPool = pool("gemini", used: 0.75)
    provider.outcomes.set([.agy: .loaded(pools: [connectedPool], overage: nil)])

    store.handleSignal(.turnCompleted(kind: .agy, isRoot: true, agyAdapterCommand: nil))
    XCTAssertEqual(provider.callCount, 0)

    store.handleSignal(.turnCompleted(kind: .agy, isRoot: true, agyAdapterCommand: connected))
    XCTAssertTrue(store.isAnyRefreshing)
    pumpMain(until: { provider.callCount == 1 && !store.isAnyRefreshing })
    XCTAssertEqual(provider.calls.get().map(\.command), ["old acp"])
    XCTAssertEqual(store.agyQuota(for: connected)?.pools, [connectedPool])
    XCTAssertEqual(store.quota(for: .agy).state, .idle)

    store.handleSignal(.turnCompleted(kind: .agy, isRoot: true, agyAdapterCommand: front))
    XCTAssertTrue(store.isAnyRefreshing)
    pumpMain(until: { provider.callCount == 2 && !store.isAnyRefreshing })
    XCTAssertEqual(provider.calls.get().map(\.command), ["old acp", "front acp"])
    XCTAssertEqual(store.quota(for: .agy).pools, [connectedPool])
  }

  func testRefreshCoalescingPermitsConfiguredIntoConnectedButNotConnectedIntoConfigured() throws {
    let first = HarnessAdapterCommand(
      executable: "/a/agy", customAdapterCommand: "a acp",
      agyLaunch: .init(executable: nil, probePrefix: []))
    let second = HarnessAdapterCommand(
      executable: "/b/agy", customAdapterCommand: "a acp",
      agyLaunch: .init(executable: nil, probePrefix: []))

    let providerA = StubHarnessUsageProvider()
    let storeA = makeStore(providerA)
    storeA.customAdapterCommandProvider = { _ in "a acp" }
    providerA.agyAdapters.set(["a acp": first])
    let gateA = AsyncGate()
    defer { gateA.release() }
    providerA.gates.set([gateA])
    providerA.outcomes.set([.agy: .loaded(pools: [pool("gemini", used: 0.2)], overage: nil)])
    let connectedTask = storeA.refresh(kinds: [.agy], isManual: true, connectedAgy: first)
    pumpMain(until: { gateA.hasEntered })
    let configuredTask = storeA.refresh(kinds: [.agy], customAdapterCommands: [.agy: "a acp"])
    XCTAssertEqual(providerA.callCount, 1)
    gateA.release()
    finish(connectedTask)
    finish(configuredTask)
    XCTAssertEqual(providerA.callCount, 1)

    let providerB = StubHarnessUsageProvider()
    let storeB = makeStore(providerB)
    storeB.customAdapterCommandProvider = { _ in "a acp" }
    providerB.agyAdapters.set(["a acp": first])
    let configuredGate = AsyncGate()
    let connectedGate = AsyncGate()
    defer {
      configuredGate.release()
      connectedGate.release()
    }
    providerB.gates.set([configuredGate, connectedGate])
    let frontPool = pool("gemini", used: 0.1)
    let oldPool = pool("gemini", used: 0.9)
    providerB.outcomes.set([.agy: .loaded(pools: [oldPool], overage: nil)])
    let runningConfigured = storeB.refresh(kinds: [.agy], customAdapterCommands: [.agy: "a acp"])
    pumpMain(until: { configuredGate.hasEntered })
    providerB.agyAdapters.set(["a acp": second])
    var notifications: [(HarnessUsageStore.AgyTarget, Bool)] = []
    storeB.onPolicyChange = { key, isManual in notifications.append((key.target, isManual)) }
    let manualConnected = storeB.refresh(kinds: [.agy], isManual: true, connectedAgy: first)
    pumpMain(until: { connectedGate.hasEntered })
    XCTAssertTrue(configuredGate.wasCancelled)
    configuredGate.release()
    connectedGate.release()
    finish(runningConfigured)
    finish(manualConnected)
    XCTAssertEqual(providerB.callCount, 2)
    XCTAssertEqual(storeB.agyQuota(for: first)?.pools, [oldPool])
    XCTAssertEqual(notifications.count, 1)
    XCTAssertEqual(notifications.first?.0, .resolved(first.target))
    XCTAssertEqual(notifications.first?.1, true)
    XCTAssertEqual(storeB.quota(for: .agy).pools, [])

    providerB.outcomes.set([.agy: .loaded(pools: [frontPool], overage: nil)])
    finish(storeB.refresh(kinds: [.agy]))
    XCTAssertEqual(storeB.quota(for: .agy).pools, [frontPool])
    XCTAssertEqual(storeB.agyQuota(for: first)?.pools, [oldPool])
  }

  func testDelayedWarningReturnsItsAnswerWithoutOverwritingALaterConfirmedRefresh() throws {
    let provider = StubHarnessUsageProvider()
    let store = makeStore(provider)
    let gate = AsyncGate()
    defer { gate.release() }
    provider.gates.set([gate])
    var notifications: [Bool] = []
    store.onPolicyChange = { _, manual in notifications.append(manual) }
    let warning = verify(store)
    pumpMain(until: { gate.hasEntered })
    let limit = pool("gemini", used: 1)
    provider.outcomes.set([.agy: .loaded(pools: [limit], overage: nil)])
    finish(store.refresh(kinds: [.agy], isManual: true))
    let confirmed = try XCTUnwrap(store.launchQuotas(agyCommand: nil)[.agy])
    XCTAssertEqual(confirmed.pools, [limit])
    uptime += 280
    wallClock += 280
    provider.outcomes.set([.agy: .loaded(pools: [pool("gemini", used: 0.1)], overage: nil)])
    gate.release()
    XCTAssertEqual(try value(warning), .notExhausted)
    XCTAssertEqual(store.launchQuotas(agyCommand: nil)[.agy], confirmed)
    XCTAssertEqual(store.quota(for: .agy), confirmed)
    XCTAssertEqual(notifications, [true])
    XCTAssertNil(store.refreshIfStale(kinds: [.agy]))
    uptime += 21
    finish(try XCTUnwrap(store.refreshIfStale(kinds: [.agy])))
    XCTAssertEqual(provider.callCount, 3)
  }

  func testFrontConfigurationCancelsOnlyTheUnsharedPreviousCommand() throws {
    let provider = StubHarnessUsageProvider()
    let store = makeStore(provider)
    let gates = [AsyncGate(), AsyncGate(), AsyncGate()]
    defer { for gate in gates { gate.release() } }
    provider.gates.set(gates)
    var requests: [Task<Void, Never>] = []
    for (index, command) in ["a acp", "b acp", "c acp"].enumerated() {
      requests.append(store.refresh(kinds: [.agy], customAdapterCommands: [.agy: command]))
      pumpMain(until: { gates[index].hasEntered })
    }
    store.customAdapterCommandProvider = { _ in "c acp" }
    store.invalidateAdapterConfiguration(
      for: .agy, scope: .workspace(UUID(), affectsFront: true, commands: .matching("a acp")))
    XCTAssertEqual(gates.map(\.wasCancelled), [true, false, false])
    store.invalidateAdapterConfiguration(for: .agy)
    XCTAssertEqual(gates.map(\.wasCancelled), [true, true, true])
    for request in requests { finish(request) }
    finish(store.refresh(kinds: [.agy]))
  }
}

extension HarnessUsageStoreTests {
  func testManualRefreshKeepsItsNotificationWhenAnAgyWarningReplacesIt() throws {
    for cancelWarning in [false, true] {
      let provider = StubHarnessUsageProvider()
      let store = makeStore(provider)
      let workspace = UUID()
      let normal = AsyncGate()
      let warning = AsyncGate()
      defer {
        normal.release()
        warning.release()
      }
      let available = pool("gemini", used: 0.25)
      provider.outcomes.set([.agy: .loaded(pools: [available], overage: nil)])
      finish(store.refresh(kinds: [.agy]))
      var notifications: [Bool] = []
      store.onPolicyChange = { _, manual in notifications.append(manual) }
      provider.gates.set([normal, warning])
      let manual = store.refresh(kinds: [.agy], isManual: true)
      pumpMain(until: { normal.hasEntered })
      let check = verify(store, workspaceId: workspace)
      pumpMain(until: { warning.hasEntered })
      if cancelWarning {
        store.invalidateAdapterConfiguration(
          for: .agy, scope: .workspace(workspace, affectsFront: false))
      }
      XCTAssertTrue(normal.wasCancelled)
      XCTAssertFalse(warning.wasCancelled)
      warning.release()
      finish(manual)
      XCTAssertEqual(notifications, [true])
      XCTAssertEqual(try value(check), cancelWarning ? .inconclusive : .notExhausted)
      XCTAssertTrue(store.canRefreshManually)
      XCTAssertEqual(provider.callCount, 3)
    }
  }

  func testUnprobeableTurnEndSkipsAndNonFrontFailureDoesNotPolluteFrontIdle() throws {
    let provider = StubHarnessUsageProvider()
    let store = makeStore(provider)
    let front = HarnessAdapterCommand(
      executable: "/front/agy", customAdapterCommand: "front acp",
      agyLaunch: .init(executable: nil, probePrefix: []))
    let other = HarnessAdapterCommand(
      executable: "/other/agy", customAdapterCommand: "other acp",
      agyLaunch: .init(executable: nil, probePrefix: []))
    let unprobeable = HarnessAdapterCommand(
      executable: "/bin/sh", arguments: ["-c", "--", "agy --mode acp \"$@\"", "_"],
      customAdapterCommand: "agy --mode acp",
      agyLaunch: .init(executable: nil, probePrefix: nil))
    store.customAdapterCommandProvider = { _ in "front acp" }
    provider.agyAdapters.set(["front acp": front, "other acp": other])

    store.handleSignal(.turnCompleted(kind: .agy, isRoot: true, agyAdapterCommand: unprobeable))
    XCTAssertEqual(provider.callCount, 0)

    provider.outcomes.set([.agy: .failed])
    finish(store.refresh(kinds: [.agy], customAdapterCommands: [.agy: "other acp"]))
    XCTAssertEqual(provider.callCount, 1)
    XCTAssertEqual(store.quota(for: .agy).state, .idle)
    XCTAssertEqual(
      store.displayedAgyQuota(command: "other acp", adapter: other)?.state, .unavailable)
  }

  func testConnectedRefreshReplacesConfiguredRefreshPreservingWorkspaceRequesters() throws {
    let provider = StubHarnessUsageProvider()
    let store = makeStore(provider)
    let adapter = HarnessAdapterCommand(
      executable: "/a/agy", customAdapterCommand: "a acp",
      agyLaunch: .init(executable: nil, probePrefix: []))
    provider.agyAdapters.set(["a acp": adapter])
    let configuredGate = AsyncGate()
    let connectedGate = AsyncGate()
    defer {
      configuredGate.release()
      connectedGate.release()
    }
    provider.gates.set([configuredGate, connectedGate])
    let ws1 = UUID()
    let ws2 = UUID()
    let configured = store.refresh(
      kinds: [.agy], customAdapterCommands: [.agy: "a acp"], workspaceId: ws1)
    pumpMain(until: { configuredGate.hasEntered })
    let connected = store.refresh(
      kinds: [.agy], customAdapterCommands: [.agy: "a acp"], workspaceId: ws2,
      connectedAgy: adapter)
    pumpMain(until: { connectedGate.hasEntered })
    XCTAssertTrue(configuredGate.wasCancelled)

    store.invalidateAdapterConfiguration(
      for: .agy, scope: .workspace(ws2, affectsFront: false, commands: .matching("a acp")))
    XCTAssertFalse(connectedGate.wasCancelled)
    store.invalidateAdapterConfiguration(
      for: .agy, scope: .workspace(ws1, affectsFront: false, commands: .matching("a acp")))
    XCTAssertTrue(connectedGate.wasCancelled)
    configuredGate.release()
    connectedGate.release()
    finish(configured)
    finish(connected)
  }
}
