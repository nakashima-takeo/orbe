import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessModelProbeStoreTests {
  func testRejoiningExpiredAgyProbeAllowsUnresolvedToCommandTransitionAfterShellPATHSettles()
    throws
  {
    let runtime = openRuntime()
    defer { runtime.finalizeForTermination() }
    let store = runtime.modelProbeStore
    let (wsA, wsB) = (UUID(), UUID())
    let isSettled = LockedBox(false)
    let enteredSettle = LockedBox(false)
    let settleGate = DispatchSemaphore(value: 0)
    let gates = [AsyncGate(), AsyncGate()]
    defer {
      settleGate.signal()
      for gate in gates { gate.release() }
    }
    provider.gates.set(gates)
    configureSettlingAgyProbe(
      on: store, runtime: runtime, isSettled: isSettled, enteredSettle: enteredSettle,
      settleGate: settleGate)
    let choice1 = HarnessModelChoice(
      configId: "model", currentValue: "gemini-old",
      options: [.init(value: "gemini-old", name: "Old")])
    let choice2 = HarnessModelChoice(
      configId: "model", currentValue: "gemini-new",
      options: [.init(value: "gemini-new", name: "New")])
    provider.outcomes.set([.agy: .fetched(choice: choice1, origin: .cliModels)])

    let initialA = try XCTUnwrap(store.probeSourceProvider(.agy, nil, wsA))
    let initialB = try XCTUnwrap(store.probeSourceProvider(.agy, nil, wsB))
    let taskA1 = Task { @MainActor in await store.fetchModels(from: initialA, condition: .always) }
    let taskB = Task { @MainActor in await store.fetchModels(from: initialB, condition: .always) }
    pumpMain(until: { enteredSettle.get() })

    runtime.invalidateAdapterConfiguration(
      for: .agy, scope: .workspace(wsA, affectsFront: false, commands: .matching(nil)))
    let rejoiningA = try XCTUnwrap(store.probeSourceProvider(.agy, nil, wsA))
    let enteredRejoin = LockedBox(false)
    let taskA2 = Task { @MainActor in
      enteredRejoin.set(true)
      return await store.fetchModels(from: rejoiningA, condition: .modelsMissing)
    }
    pumpMain(until: { enteredRejoin.get() })
    settleGate.signal()
    pumpMain(until: { gates[0].hasEntered })
    gates[0].release()
    _ = try HarnessEngineTestSupport.awaitMain { await taskA1.value }
    _ = try HarnessEngineTestSupport.awaitMain { await taskB.value }

    provider.outcomes.set([.agy: .fetched(choice: choice2, origin: .cliModels)])
    pumpMain(until: { gates[1].hasEntered })
    gates[1].release()
    let responseA2 = try HarnessEngineTestSupport.awaitMain { await taskA2.value }
    XCTAssertEqual(responseA2.result, .fetched(choice2, origin: .cliModels, efforts: [:]))
    XCTAssertEqual(provider.calls.get().count, 2)
  }

  private func configureSettlingAgyProbe(
    on store: HarnessModelProbeStore, runtime: HarnessRuntime,
    isSettled: LockedBox<Bool>, enteredSettle: LockedBox<Bool>, settleGate: DispatchSemaphore
  ) {
    let unresolved = AgySubcommandResolution.failed(.adapterNotInstalled(.agy))
    let settled = AgySubcommandResolution.command(
      .init(executable: "/settled/agy", arguments: ["models"], environment: [:]))
    store.probeSourceProvider = { [weak runtime] kind, command, workspaceId in
      guard let runtime else { return nil }
      return HarnessProbeSource(
        kind: kind, workspaceId: workspaceId, customAdapterCommand: command,
        agyModels: isSettled.get() ? settled : unresolved,
        globalGeneration: runtime.adapterConfiguration.globalGeneration(for: kind),
        workspaceGeneration: runtime.adapterConfiguration.workspaceGeneration(
          for: kind, workspaceId: workspaceId))
    }
    store.settleShellPATH = {
      guard !isSettled.get() else { return }
      enteredSettle.set(true)
      _ = settleGate.wait(timeout: .now() + 10)
      isSettled.set(true)
    }
  }
}
