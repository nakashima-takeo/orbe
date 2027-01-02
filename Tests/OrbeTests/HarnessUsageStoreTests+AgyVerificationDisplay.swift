import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension HarnessUsageStoreTests {
  func testVerificationForOutdatedExecutableUpdatesItsTargetAndPreservesFrontQuota() throws {
    let provider = StubHarnessUsageProvider()
    let store = makeStore(provider)
    let connected = HarnessAdapterCommand(
      executable: "/old/agy", arguments: ["acp"], customAdapterCommand: "agy acp",
      agyLaunch: .init(executable: nil, probePrefix: []))
    let current = HarnessAdapterCommand(
      executable: "/new/agy", arguments: ["acp"], customAdapterCommand: "agy acp",
      agyLaunch: .init(executable: nil, probePrefix: []))
    store.customAdapterCommandProvider = { _ in "agy acp" }
    provider.agyAdapters.set(["agy acp": current])
    let frontPool = pool("gemini", used: 0.1)
    provider.outcomes.set([.agy: .loaded(pools: [frontPool], overage: nil)])
    finish(store.refresh(kinds: [.agy]))
    XCTAssertEqual(store.quota(for: .agy).pools, [frontPool])

    let manualGate = AsyncGate()
    let verifyGate = AsyncGate()
    defer {
      manualGate.release()
      verifyGate.release()
    }
    provider.gates.set([manualGate, verifyGate])
    var notifications: [(HarnessUsageStore.AgyTarget, Bool)] = []
    store.onPolicyChange = { key, isManual in notifications.append((key.target, isManual)) }
    let manual = store.refresh(kinds: [.agy], isManual: true, connectedAgy: connected)
    pumpMain(until: { manualGate.hasEntered })
    let verification = verify(store, workspaceId: UUID(), command: "agy acp", connected: connected)
    pumpMain(until: { verifyGate.hasEntered })
    XCTAssertTrue(manualGate.wasCancelled)

    let exhausted = pool("gemini", used: 1)
    provider.outcomes.set([.agy: .loaded(pools: [exhausted], overage: nil)])
    manualGate.release()
    verifyGate.release()
    finish(manual)
    XCTAssertEqual(
      try value(verification),
      HarnessFallbackFixtures.verifiedAgyExhaustion(exhausted, querySerial: 3))
    XCTAssertEqual(store.agyQuota(for: connected)?.pools, [exhausted])
    XCTAssertEqual(store.quota(for: .agy).pools, [frontPool])
    XCTAssertEqual(notifications.count, 1)
    XCTAssertEqual(notifications.first?.0, .resolved(connected.target))
    XCTAssertEqual(notifications.first?.1, true)
    XCTAssertTrue(store.latestAgyVerification.isEmpty)
  }

  func testDisplayedAgyQuotaReflectsRefreshingAcrossConfirmedStatesAndVerification() throws {
    let provider = StubHarnessUsageProvider()
    let store = makeStore(provider)
    let gate = AsyncGate()
    defer { gate.release() }
    provider.gates.set([gate])

    let checkInitial = verify(store, workspaceId: UUID())
    pumpMain(until: { gate.hasEntered })
    let initialDisplay = try XCTUnwrap(
      store.displayedAgyQuota(command: nil, adapter: Self.agyAdapter))
    XCTAssertEqual(initialDisplay.state, .loading)
    XCTAssertTrue(initialDisplay.isRefreshing)
    provider.outcomes.set([.agy: .unavailable])
    gate.release()
    XCTAssertEqual(try value(checkInitial), .inconclusive)
    XCTAssertEqual(
      store.displayedAgyQuota(command: nil, adapter: Self.agyAdapter)?.state, .unavailable)

    let unavailableGate = AsyncGate()
    defer { unavailableGate.release() }
    provider.gates.set([unavailableGate])
    let checkUnavailable = verify(store, workspaceId: UUID())
    pumpMain(until: { unavailableGate.hasEntered })
    let refreshingUnavailable = try XCTUnwrap(
      store.displayedAgyQuota(command: nil, adapter: Self.agyAdapter))
    XCTAssertEqual(refreshingUnavailable.state, .loading)
    XCTAssertTrue(refreshingUnavailable.isRefreshing)
    let loadedPool = pool("gemini", used: 0.25)
    provider.outcomes.set([.agy: .loaded(pools: [loadedPool], overage: nil)])
    unavailableGate.release()
    XCTAssertEqual(try value(checkUnavailable), .notExhausted)

    let loadedGate = AsyncGate()
    defer { loadedGate.release() }
    provider.gates.set([loadedGate])
    let refreshLoaded = store.refresh(kinds: [.agy])
    pumpMain(until: { loadedGate.hasEntered })
    let refreshingLoaded = try XCTUnwrap(
      store.displayedAgyQuota(command: nil, adapter: Self.agyAdapter))
    XCTAssertEqual(refreshingLoaded.state, .loaded)
    XCTAssertEqual(refreshingLoaded.pools, [loadedPool])
    XCTAssertTrue(refreshingLoaded.isRefreshing)
    loadedGate.release()
    finish(refreshLoaded)
    XCTAssertEqual(
      store.displayedAgyQuota(command: nil, adapter: Self.agyAdapter)?.isRefreshing, false)
  }

  func testUsagePopoverRefreshButtonTracksOnlyDisplayedAgyTargetAcrossRefreshAndVerification()
    throws
  {
    let provider = StubHarnessUsageProvider()
    let store = makeStore(provider)
    store.isAdapterMutating = { $0 == .codex }
    store.customAdapterCommandProvider = { _ in "front acp" }
    let frontTarget = HarnessUsageTarget(
      readState: { .init(activeKind: .agy, activeModel: nil, contextUsage: nil, location: nil) },
      usageStore: store, previewNow: nil)
    let window = mountUsagePopover(target: frontTarget)
    defer { window.contentView = nil }
    func isButtonEnabled() throws -> Bool {
      let nodes = try accessibilityNodes(in: window)
      return try XCTUnwrap(findButton(titled: L10n.string(.harnessUsageRefresh, .ja), in: nodes))
        .isEnabled == true
    }

    let otherRefreshGate = AsyncGate()
    let sameVerifyGate = AsyncGate()
    defer {
      otherRefreshGate.release()
      sameVerifyGate.release()
    }
    provider.gates.set([otherRefreshGate, sameVerifyGate])
    let otherRefresh = store.refresh(
      kinds: [.agy], customAdapterCommands: [.agy: "other acp"], workspaceId: UUID())
    pumpMain(until: { otherRefreshGate.hasEntered })
    flush(window)
    XCTAssertFalse(frontTarget.isRefreshing)
    XCTAssertTrue(frontTarget.canRefreshManually)
    XCTAssertTrue(try isButtonEnabled())

    let sameVerify = verify(store, workspaceId: UUID(), command: "front acp")
    pumpMain(until: { sameVerifyGate.hasEntered })
    flush(window)
    XCTAssertTrue(frontTarget.isRefreshing)
    XCTAssertFalse(frontTarget.canRefreshManually)
    XCTAssertFalse(try isButtonEnabled())

    otherRefreshGate.release()
    finish(otherRefresh)
    flush(window)
    XCTAssertTrue(frontTarget.isRefreshing)
    XCTAssertFalse(try isButtonEnabled())

    provider.outcomes.set([.agy: .loaded(pools: [pool("gemini")], overage: nil)])
    sameVerifyGate.release()
    XCTAssertEqual(try value(sameVerify), .notExhausted)
    flush(window)
    XCTAssertFalse(frontTarget.isRefreshing)
    XCTAssertTrue(frontTarget.canRefreshManually)
    XCTAssertTrue(try isButtonEnabled())
  }

  private func mountUsagePopover(target: HarnessUsageTarget) -> OrbeWindowFake {
    enableSwiftUIAccessibility()
    let popover = HarnessUsagePopoverModel(workspaceId: UUID(), tabId: 1, target: target)
    let window = OrbeWindowFake()
    window.setFrame(NSRect(x: 0, y: 0, width: 360, height: 480), display: false)
    window.contentView = NSHostingView(
      rootView: HarnessUsagePopoverCard(model: popover, maxHeight: 480)
        .frame(width: 340)
        .environment(\.localization, LocalizationStore(language: .ja))
        .environment(\.chromeFontResolver, ChromeFontResolver()))
    flush(window)
    return window
  }
}
