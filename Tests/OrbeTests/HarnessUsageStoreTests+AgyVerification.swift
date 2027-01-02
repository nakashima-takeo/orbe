import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension HarnessUsageStoreTests {
  func testAgyVerificationsOfDifferentResolvedCommandsInTheSameWorkspaceAreIndependent() throws {
    let workspace = UUID()
    func connected(_ executable: String, path: String) -> HarnessAdapterCommand {
      .init(executable: executable, arguments: ["acp"], environment: ["PATH": path])
    }
    for other in [connected("/b/agy", path: "/a"), connected("/a/agy", path: "/b")] {
      let provider = StubHarnessUsageProvider()
      let store = makeStore(provider)
      let first = AsyncGate()
      let second = AsyncGate()
      provider.gates.set([first, second])
      defer {
        first.release()
        second.release()
      }
      let earlier = verify(
        store, workspaceId: workspace, connected: connected("/a/agy", path: "/a"))
      pumpMain(until: { first.hasEntered })
      let later = verify(store, workspaceId: workspace, connected: other)
      pumpMain(until: { second.hasEntered })
      XCTAssertFalse(first.wasCancelled)

      let limit = pool("gemini", used: 1)
      provider.outcomes.set([.agy: .loaded(pools: [limit], overage: nil)])
      first.release()
      XCTAssertEqual(try value(earlier), HarnessFallbackFixtures.verifiedAgyExhaustion(limit))
      provider.outcomes.set([.agy: .loaded(pools: [pool("gemini")], overage: nil)])
      second.release()
      XCTAssertEqual(try value(later), .notExhausted)
      XCTAssertEqual(provider.callCount, 2)
      XCTAssertFalse(store.isAnyRefreshing)
    }
  }

  func testVerificationOfThePreviousExecutableKeepsTheLimitOfTheCurrentOne() throws {
    let cases: [(HarnessUsageFetchOutcome, HarnessAgyExhaustionVerification)] = [
      (.loaded(pools: [pool("gemini", used: 0.1)], overage: nil), .notExhausted),
      (.failed, .inconclusive),
    ]
    for (outcome, verdict) in cases {
      let provider = StubHarnessUsageProvider()
      let store = makeStore(provider)
      let gate = AsyncGate()
      provider.gates.set([gate])
      defer { gate.release() }
      let verification = verify(store, workspaceId: UUID())
      pumpMain(until: { gate.hasEntered })

      provider.agyAdapters.set([nil: .init(executable: "/b/agy", arguments: ["acp"])])
      let limit = pool("gemini", used: 1)
      provider.outcomes.set([.agy: .loaded(pools: [limit], overage: nil)])
      finish(store.refresh(kinds: [.agy]))
      provider.outcomes.set([.agy: outcome])
      gate.release()

      XCTAssertEqual(try value(verification), verdict)
      XCTAssertEqual(store.launchQuotas(agyCommand: nil)[.agy]?.pools, [limit])
      XCTAssertEqual(store.quota(for: .agy).pools, [limit])
      XCTAssertFalse(store.isAnyRefreshing)
      finish(store.refresh(kinds: [.agy], force: false))
      XCTAssertEqual(provider.callCount, 2)
    }
  }

  func testAgyVerificationSupersedesOnlyTheSameWorkspaceAndCommand() throws {
    let workspace = UUID()
    for (other, command, supersedes) in [
      (workspace, "a acp", true), (UUID(), "a acp", false), (workspace, "b acp", false),
    ] {
      let provider = StubHarnessUsageProvider()
      let store = makeStore(provider)
      let first = AsyncGate()
      let second = AsyncGate()
      provider.gates.set([first, second])
      defer {
        first.release()
        second.release()
      }
      let earlier = verify(store, workspaceId: workspace, command: "a acp")
      pumpMain(until: { first.hasEntered })
      let later = verify(store, workspaceId: other, command: command)
      pumpMain(until: { second.hasEntered })
      XCTAssertEqual(provider.calls.get().map(\.command), ["a acp", command])
      XCTAssertEqual(first.wasCancelled, supersedes)

      let exhausted = pool("gemini", used: 1, resetsAt: baseDate + 600)
      let verified = HarnessFallbackFixtures.verifiedAgyExhaustion(
        exhausted, querySerial: supersedes ? 2 : 1)
      let laterPool = supersedes ? exhausted : pool("gemini")
      provider.outcomes.set([.agy: .loaded(pools: [laterPool], overage: nil)])
      second.release()
      XCTAssertEqual(try value(later), supersedes ? verified : .notExhausted)
      if supersedes {
        XCTAssertEqual(try value(earlier), verified)
        XCTAssertEqual(provider.callCount, 2)
        XCTAssertFalse(store.isAnyRefreshing)
        continue
      }
      XCTAssertTrue(store.isAnyRefreshing)
      XCTAssertEqual(
        store.displayedAgyQuota(command: "a acp", adapter: provider.agyAdapter(for: "a acp"))?
          .isRefreshing,
        true)
      XCTAssertFalse(store.quota(for: .agy).isRefreshing)
      provider.outcomes.set([.agy: .loaded(pools: [exhausted], overage: nil)])
      first.release()
      XCTAssertEqual(try value(earlier), verified)
      let current = command == "a acp" ? laterPool : exhausted
      XCTAssertEqual(store.launchQuotas(agyCommand: "a acp")[.agy]?.pools, [current])
      XCTAssertEqual(store.launchQuotas(agyCommand: command)[.agy]?.pools, [laterPool])
      XCTAssertFalse(store.isAnyRefreshing)
      XCTAssertFalse(store.hasActiveProbes)
      store.customAdapterCommandProvider = { _ in "a acp" }
      XCTAssertNil(store.refreshIfStale(kinds: [.agy]))
    }
  }

  func testStaleRefreshIntervalIsSeparateForEachAgyCommand() {
    let provider = StubHarnessUsageProvider()
    let store = makeStore(provider)
    provider.outcomes.set([.agy: .loaded(pools: [pool("gemini")], overage: nil)])
    for command in ["a acp", "b acp", "a acp"] {
      store.customAdapterCommandProvider = { _ in command }
      finish(store.refreshIfStale(kinds: [.agy]))
      XCTAssertNil(store.refreshIfStale(kinds: [.agy]))
    }
    XCTAssertEqual(provider.calls.get().map(\.command), ["a acp", "b acp"])
  }

  func testGlobalChangeKeepsUsageOnlyForUnchangedAgyAdapters() {
    let provider = StubHarnessUsageProvider()
    let store = makeStore(provider)
    let limit = pool("gemini", used: 1)
    provider.outcomes.set([.agy: .loaded(pools: [limit], overage: nil)])
    for command in ["a acp", "b acp"] {
      finish(store.refresh(kinds: [.agy], customAdapterCommands: [.agy: command]))
      XCTAssertEqual(store.launchQuotas(agyCommand: command)[.agy]?.pools, [limit])
    }

    provider.agyAdapters.mutate {
      $0["b acp"] = HarnessAdapterCommand(executable: "/b/agy", arguments: ["acp"])
    }
    store.invalidateAdapterConfiguration(for: .agy, scope: .all)

    XCTAssertEqual(store.launchQuotas(agyCommand: "a acp")[.agy]?.pools, [limit])
    XCTAssertNil(store.launchQuotas(agyCommand: "b acp")[.agy])
    finish(store.refresh(kinds: [.agy], force: false))
    XCTAssertEqual(provider.calls.get().map(\.command), ["a acp", "b acp", nil])
  }

  func testAgyVerificationUsesItsOwnResultWhenSharedUsageChangesBeforeDelivery() throws {
    let provider = StubHarnessUsageProvider()
    let store = makeStore(provider)
    let pools = [pool("gemini"), pool("3p", used: 1, resetsAt: baseDate + 120)]
    provider.outcomes.set([.agy: .loaded(pools: pools, overage: nil)])
    let observer = store.addChangeObserver { kind in
      guard kind == .agy, store.agyQuota(for: Self.agyAdapter)?.state == .loaded else { return }
      store.handleSignal(
        .quotaStatusUpdated(
          kind: .agy, status: HarnessACPQuotaStatus(pools: []),
          agyAdapterCommand: Self.agyAdapter))
    }
    defer { store.removeChangeObserver(observer) }
    let task = verify(store, model: "claude-sonnet-4", workspaceId: UUID())
    XCTAssertEqual(
      try value(task), HarnessFallbackFixtures.verifiedAgyExhaustion(pools[1], other: [pools[0]]))
    XCTAssertEqual(store.agyQuota(for: Self.agyAdapter)?.state, .unavailable)
    XCTAssertEqual(store.quota(for: .agy).state, .unavailable)
  }

  func testAgyVerificationCancelsOnlyRefreshesOfTheSameCommand() throws {
    let outdated = HarnessAdapterCommand(executable: "/old/agy", arguments: ["acp"])
    let cases: [(command: String?, connected: HarnessAdapterCommand?)] = [
      ("front acp", nil), ("front acp", outdated), (nil, nil),
    ]
    for (command, connected) in cases {
      let cancels = command != nil && connected == nil
      let provider = StubHarnessUsageProvider()
      let store = makeStore(provider)
      store.customAdapterCommandProvider = { _ in "front acp" }
      let normal = AsyncGate()
      let verification = AsyncGate()
      provider.gates.set([normal, verification])
      defer {
        normal.release()
        verification.release()
      }
      let refresh = store.refresh(kinds: [.agy])
      pumpMain(until: { normal.hasEntered })
      let check = verify(
        store, workspaceId: UUID(), command: .some(command), connected: connected)
      pumpMain(until: { verification.hasEntered })
      XCTAssertEqual(normal.wasCancelled, cancels)
      XCTAssertEqual(provider.calls.get().map(\.command), ["front acp", command])
      let available = pool("gemini")
      provider.outcomes.set([.agy: .loaded(pools: [available], overage: nil)])
      normal.release()
      finish(refresh)
      XCTAssertEqual(
        store.launchQuotas(agyCommand: "front acp")[.agy]?.state, cancels ? nil : .loaded)
      XCTAssertEqual(store.quota(for: .agy).pools, cancels ? [] : [available])
      XCTAssertTrue(store.isAnyRefreshing)
      let exhausted = pool("gemini", used: 1, resetsAt: baseDate + 3_600)
      provider.outcomes.set([.agy: .loaded(pools: [exhausted], overage: nil)])
      verification.release()
      XCTAssertEqual(
        try value(check), HarnessFallbackFixtures.verifiedAgyExhaustion(exhausted, querySerial: 2))
      XCTAssertEqual(
        store.launchQuotas(agyCommand: "front acp")[.agy]?.pools, [cancels ? exhausted : available])
      XCTAssertFalse(store.isAnyRefreshing)
    }
  }

  func testCancelledRefreshRetainsOnlyTheConfirmedQuotaOfItsCommand() throws {
    let provider = StubHarnessUsageProvider()
    let store = makeStore(provider)
    let workspace = UUID()
    let limit = pool("gemini", used: 1)
    provider.outcomes.set([.agy: .loaded(pools: [limit], overage: nil)])
    finish(store.refresh(kinds: [.agy], customAdapterCommands: [.agy: "a acp"]))
    let other = pool("gemini", used: 0.1)
    store.customAdapterCommandProvider = { _ in "b acp" }
    provider.outcomes.set([.agy: .loaded(pools: [other], overage: nil)])
    finish(store.refresh(kinds: [.agy], customAdapterCommands: [.agy: "b acp"]))
    let normal = AsyncGate()
    let warning = AsyncGate()
    provider.gates.set([normal, warning])
    defer {
      normal.release()
      warning.release()
    }
    let refresh = store.refresh(kinds: [.agy], customAdapterCommands: [.agy: "a acp"])
    pumpMain(until: { normal.hasEntered })
    let verification = verify(store, workspaceId: workspace, command: "a acp")
    pumpMain(until: { warning.hasEntered })
    finish(refresh)
    XCTAssertTrue(normal.wasCancelled)
    XCTAssertEqual(store.launchQuotas(agyCommand: "a acp")[.agy]?.pools, [limit])
    XCTAssertEqual(store.quota(for: .agy).pools, [other])
    provider.outcomes.set([.agy: .failed])
    warning.release()
    XCTAssertEqual(try value(verification), .inconclusive)
  }

  func testManualRefreshRemainsObservableDuringAgyVerification() throws {
    let provider = StubHarnessUsageProvider()
    let store = makeStore(provider)
    store.isAdapterMutating = { $0 == .codex }
    store.customAdapterCommandProvider = { _ in "front acp" }
    let target = HarnessUsageTarget(
      readState: {
        .init(activeKind: .agy, activeModel: nil, contextUsage: nil, location: nil)
      }, usageStore: store, previewNow: nil)
    let popover = HarnessUsagePopoverModel(workspaceId: UUID(), tabId: 1, target: target)
    let verification = AsyncGate()
    let manual = AsyncGate()
    provider.gates.set([verification, manual])
    defer {
      verification.release()
      manual.release()
    }
    let check = verify(store, workspaceId: UUID(), command: .some(nil))
    pumpMain(until: { verification.hasEntered })
    enableSwiftUIAccessibility()
    let view = HarnessUsagePopoverCard(model: popover, maxHeight: 480)
      .frame(width: 340)
      .environment(\.localization, LocalizationStore(language: .ja))
      .environment(\.chromeFontResolver, ChromeFontResolver())
    let window = OrbeWindowFake()
    window.setFrame(NSRect(x: 0, y: 0, width: 360, height: 480), display: false)
    window.contentView = NSHostingView(rootView: view)
    defer { window.contentView = nil }
    flush(window)
    func refreshButton() throws -> AXNode {
      let nodes = try accessibilityNodes(in: window)
      return try XCTUnwrap(findButton(titled: L10n.string(.harnessUsageRefresh, .ja), in: nodes))
    }
    var manualUpdates = 0
    store.onPolicyChange = { key, isManual in
      if key.kind == .agy, isManual { manualUpdates += 1 }
    }
    XCTAssertTrue(store.isAnyRefreshing)
    let button = try refreshButton()
    XCTAssertEqual(button.isEnabled, true)
    XCTAssertTrue(button.performPress())
    pumpMain(until: { manual.hasEntered })
    XCTAssertEqual(provider.calls.get().map(\.command), [nil, "front acp"])
    XCTAssertEqual(manualUpdates, 0)
    XCTAssertEqual(try refreshButton().isEnabled, false)
    provider.outcomes.set([.agy: .loaded(pools: [pool("gemini")], overage: nil)])
    manual.release()
    pumpMain(until: { store.canRefreshManually })
    XCTAssertEqual(try refreshButton().isEnabled, true)
    XCTAssertTrue(store.isAnyRefreshing)
    XCTAssertEqual(manualUpdates, 1)
    provider.outcomes.set([.agy: .failed])
    verification.release()
    XCTAssertEqual(try value(check), .inconclusive)
    XCTAssertFalse(store.isAnyRefreshing)
    XCTAssertEqual(try refreshButton().isEnabled, true)
    XCTAssertEqual(manualUpdates, 1)
  }

  func testAgyVerificationCannotAdoptResultsAcrossConfigurationChanges() throws {
    let id = UUID()
    for scope in [HarnessAdapterInvalidationScope.all, .workspace(id, affectsFront: false)] {
      let provider = StubHarnessUsageProvider(resumeOnCancel: false)
      let store = makeStore(provider)
      let stale = AsyncGate()
      provider.gates.set([stale])
      defer { stale.release() }
      let original = verify(store, workspaceId: id)
      pumpMain(until: { stale.hasEntered })
      store.invalidateAdapterConfiguration(for: .agy, scope: scope)
      XCTAssertTrue(stale.wasCancelled)
      XCTAssertTrue(store.isKindInUse(.agy))
      if scope == .all { finish(store.refresh(kinds: [.agy])) }

      let current = pool("gemini")
      provider.outcomes.set([.agy: .loaded(pools: [current], overage: nil)])
      XCTAssertEqual(try value(verify(store, workspaceId: id)), .notExhausted)
      provider.outcomes.set([.agy: .loaded(pools: [pool("gemini", used: 1)], overage: nil)])
      stale.release()
      XCTAssertEqual(try value(original), .inconclusive)
      XCTAssertEqual(store.quota(for: .agy).pools, [current])
      XCTAssertFalse(store.hasActiveProbes)
    }
  }

  func testBackgroundChangePreservesOtherVerificationsAndTheRefreshInterval() throws {
    let provider = StubHarnessUsageProvider()
    let store = makeStore(provider)
    let available = pool("gemini")
    provider.outcomes.set([.agy: .loaded(pools: [available], overage: nil)])
    finish(store.refresh(kinds: [.agy]))
    let first = AsyncGate()
    let second = AsyncGate()
    provider.gates.set([first, second])
    defer {
      first.release()
      second.release()
    }
    let id = UUID()
    let affected = verify(store, workspaceId: id, command: "shared acp")
    pumpMain(until: { first.hasEntered })
    let unaffected = verify(store, workspaceId: UUID(), command: "shared acp")
    pumpMain(until: { second.hasEntered })
    store.invalidateAdapterConfiguration(for: .agy, scope: .workspace(id, affectsFront: false))
    XCTAssertTrue(first.wasCancelled)
    XCTAssertFalse(second.wasCancelled)
    XCTAssertEqual(try value(affected), .inconclusive)
    XCTAssertTrue(store.isAnyRefreshing)
    XCTAssertEqual(store.quota(for: .agy).pools, [available])
    XCTAssertNil(store.refreshIfStale(kinds: [.agy]))
    second.release()
    XCTAssertEqual(try value(unaffected), .notExhausted)
    XCTAssertFalse(store.isAnyRefreshing)
    XCTAssertEqual(provider.callCount, 3)
  }

  func testTerminationCancelsAndDrainsEveryAgyVerification() throws {
    let provider = StubHarnessUsageProvider()
    let store = makeStore(provider)
    let first = AsyncGate()
    let second = AsyncGate()
    provider.gates.set([first, second])
    let earlier = verify(store, workspaceId: UUID())
    pumpMain(until: { first.hasEntered })
    let later = verify(store, workspaceId: UUID())
    pumpMain(until: { second.hasEntered })
    HarnessEngineTestSupport.awaitMainVoid { await store.cancelAllAndWait() }
    XCTAssertTrue(first.wasCancelled)
    XCTAssertTrue(second.wasCancelled)
    XCTAssertFalse(store.hasActiveProbes)
    XCTAssertEqual(try value(earlier), .inconclusive)
    XCTAssertEqual(try value(later), .inconclusive)
    XCTAssertEqual(try value(verify(store, workspaceId: UUID())), .inconclusive)
    XCTAssertEqual(provider.callCount, 2)
  }
}
