import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessUsageStoreTests {
  func testManualAgyRefreshCancelsOnSelfWorkspaceOrGlobalCommandChange() throws {
    let wsA = UUID()
    try assertNonFrontManualAgyRefreshCancellation(wsA: wsA)
    try assertFrontManualAgyRefreshCancellation(wsA: wsA)
  }

  private func assertNonFrontManualAgyRefreshCancellation(wsA: UUID) throws {
    let cases: [(workspaceId: UUID?, scope: HarnessAdapterInvalidationScope)] = [
      (wsA, .workspace(wsA, affectsFront: false, commands: .matching("a acp"))),
      (
        wsA,
        .globalCommand(
          affectedWorkspaces: [wsA], retainedWorkspaces: [], affectsFront: false,
          commands: .matching("a acp"))
      ),
      (
        nil,
        .globalCommand(
          affectedWorkspaces: [wsA], retainedWorkspaces: [], affectsFront: false,
          commands: .matching("a acp"))
      ),
    ]
    for item in cases {
      let provider = StubHarnessUsageProvider()
      let store = makeStore(provider)
      store.customAdapterCommandProvider = { _ in "a acp" }
      let gate = AsyncGate()
      defer { gate.release() }
      provider.gates.set([gate])

      let task = store.refresh(
        kinds: [.agy], force: true, isManual: true,
        customAdapterCommands: [.agy: "a acp"], workspaceId: item.workspaceId)
      pumpMain(until: { gate.hasEntered })

      store.invalidateAdapterConfiguration(for: .agy, scope: item.scope)
      XCTAssertTrue(gate.wasCancelled)
      gate.release()
      finish(task)
      let adapterA = try XCTUnwrap(provider.agyAdapter(for: "a acp"))
      XCTAssertFalse(store.isRefreshing(agyTarget: .resolved(adapterA)))
      XCTAssertEqual(provider.calls.get().count, 1)
    }
  }

  private func assertFrontManualAgyRefreshCancellation(wsA: UUID) throws {
    let cases: [(workspaceId: UUID?, scope: HarnessAdapterInvalidationScope)] = [
      (wsA, .workspace(wsA, affectsFront: true, commands: .matching("a acp"))),
      (
        nil,
        .globalCommand(
          affectedWorkspaces: [wsA], retainedWorkspaces: [], affectsFront: true,
          commands: .matching("a acp"))
      ),
    ]
    for item in cases {
      let provider = StubHarnessUsageProvider()
      let store = makeStore(provider)
      store.customAdapterCommandProvider = { _ in "a acp" }
      let gateA = AsyncGate()
      let gateB = AsyncGate()
      defer {
        gateA.release()
        gateB.release()
      }
      provider.gates.set([gateA, gateB])

      let task = store.refresh(
        kinds: [.agy], force: true, isManual: true,
        customAdapterCommands: [.agy: "a acp"], workspaceId: item.workspaceId)
      pumpMain(until: { gateA.hasEntered })

      store.customAdapterCommandProvider = { _ in "b acp" }
      store.invalidateAdapterConfiguration(for: .agy, scope: item.scope)
      XCTAssertTrue(gateA.wasCancelled)
      gateA.release()
      finish(task)
      pumpMain(until: { gateB.hasEntered })
      gateB.release()
      pumpMain(until: { !store.isAnyRefreshing && !store.hasActiveProbes })
      let adapterA = try XCTUnwrap(provider.agyAdapter(for: "a acp"))
      let adapterB = try XCTUnwrap(provider.agyAdapter(for: "b acp"))
      XCTAssertFalse(store.isRefreshing(agyTarget: .resolved(adapterA)))
      XCTAssertFalse(store.isRefreshing(agyTarget: .resolved(adapterB)))
      XCTAssertEqual(provider.calls.get().map(\.command), ["a acp", "b acp"])
    }
  }

  func testOtherWorkspaceInvalidationDoesNotCancelUnscopedAgyRefreshSharingVerification() throws {
    let provider = StubHarnessUsageProvider()
    let store = makeStore(provider)
    store.customAdapterCommandProvider = { _ in "shared acp" }
    let wsA = UUID()
    let firstGate = AsyncGate()
    let verifyGate = AsyncGate()
    defer {
      firstGate.release()
      verifyGate.release()
    }
    provider.gates.set([firstGate, verifyGate])

    let wsRefresh = store.refresh(
      kinds: [.agy], force: true, customAdapterCommands: [.agy: "shared acp"], workspaceId: wsA)
    pumpMain(until: { firstGate.hasEntered })
    let verification = verify(store, workspaceId: wsA, command: "shared acp")
    pumpMain(until: { verifyGate.hasEntered })
    XCTAssertTrue(firstGate.wasCancelled)

    let unscoped = store.refresh(
      kinds: [.agy], force: true, customAdapterCommands: [.agy: "shared acp"], workspaceId: nil)
    store.invalidateAdapterConfiguration(
      for: .agy,
      scope: .workspace(wsA, affectsFront: false, commands: .matching("shared acp")))

    XCTAssertFalse(verifyGate.wasCancelled)
    let available = pool("gemini", used: 0.2)
    provider.outcomes.set([.agy: .loaded(pools: [available], overage: nil)])
    verifyGate.release()
    finish(wsRefresh)
    finish(unscoped)
    XCTAssertEqual(try value(verification), .inconclusive)
    XCTAssertEqual(store.launchQuotas(agyCommand: "shared acp")[.agy]?.pools, [available])
  }
}
