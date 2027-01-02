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

  func testMultipleExpiredRejoinersShareSettledAgyProbeAndAvoidCwdDuplicateProbe() throws {
    let runtime = openRuntime()
    defer { runtime.finalizeForTermination() }
    let store = runtime.modelProbeStore
    let (wsA, wsB, wsC) = (UUID(), UUID(), UUID())
    let (isSettled, enteredSettle) = (LockedBox(false), LockedBox(false))
    let settleGate = DispatchSemaphore(value: 0)
    let gates = [AsyncGate(), AsyncGate()]
    defer {
      settleGate.signal()
      for gate in gates { gate.release() }
    }
    provider.gates.set(gates)
    configureCwdSettlingAgyProbe(
      on: store, runtime: runtime, isSettled: isSettled, enteredSettle: enteredSettle,
      settleGate: settleGate)
    let choice1 = HarnessModelChoice(
      configId: "model", currentValue: "gemini-1", options: [.init(value: "gemini-1", name: "1")])
    provider.outcomes.set([.agy: .fetched(choice: choice1, origin: .cliModels)])

    let initialTasks = try [wsA, wsB].map { ws in
      let source = try XCTUnwrap(store.probeSourceProvider(.agy, "agy acp", ws))
      return Task { @MainActor in await store.fetchModels(from: source, condition: .always) }
    }
    pumpMain(until: { enteredSettle.get() })

    for ws in [wsA, wsC] {
      runtime.invalidateAdapterConfiguration(
        for: .agy, scope: .workspace(ws, affectsFront: false, commands: .matching("agy acp")))
    }
    var entered = 0
    let tasks: [Task<HarnessModelProbeResponse, Never>] = try [wsA, wsC].map { ws in
      let source = try XCTUnwrap(store.probeSourceProvider(.agy, "agy acp", ws))
      return Task { @MainActor in
        entered += 1
        return await store.fetchModels(from: source, condition: .modelsMissing)
      }
    }
    pumpMain(until: { entered == 2 })
    settleGate.signal()
    pumpMain(until: { gates[0].hasEntered })

    let directSource = try XCTUnwrap(store.probeSourceProvider(.agy, "agy acp", UUID()))
    XCTAssertNil(directSource.cwd)
    let directKey = HarnessModelProbeStore.ProbeKey(directSource)
    let taskDirect = Task { @MainActor in
      await store.fetchModels(from: directSource, condition: .modelsMissing)
    }
    pumpMain(until: { gates[1].hasEntered })
    XCTAssertNotNil(store.runningProbes[directKey]?.settledSource)

    gates[0].release()
    for task in initialTasks { _ = try HarnessEngineTestSupport.awaitMain { await task.value } }
    try assertRejoinersShareSettledProbe(
      store: store, directKey: directKey, gate: gates[1], workspaces: [wsA, wsC],
      tasks: tasks + [taskDirect])
  }

  private func assertRejoinersShareSettledProbe(
    store: HarnessModelProbeStore,
    directKey: HarnessModelProbeStore.ProbeKey,
    gate: AsyncGate,
    workspaces: Set<UUID>,
    tasks: [Task<HarnessModelProbeResponse, Never>]
  ) throws {
    let expected = HarnessModelChoice(
      configId: "model", currentValue: "gemini-2", options: [.init(value: "gemini-2", name: "2")])
    pumpMain(until: {
      gate.wasCancelled
        || provider.calls.get().count > 2
        || store.runningProbes[directKey]?.requestingWorkspaces.isSuperset(of: workspaces) == true
    })
    XCTAssertFalse(gate.wasCancelled)
    provider.outcomes.set([.agy: .fetched(choice: expected, origin: .cliModels)])
    gate.release()
    for task in tasks {
      let response = try HarnessEngineTestSupport.awaitMain { await task.value }
      XCTAssertEqual(response.result, .fetched(expected, origin: .cliModels, efforts: [:]))
    }
    XCTAssertEqual(provider.calls.get().count, 2)
  }

  private func configureCwdSettlingAgyProbe(
    on store: HarnessModelProbeStore, runtime: HarnessRuntime,
    isSettled: LockedBox<Bool>, enteredSettle: LockedBox<Bool>, settleGate: DispatchSemaphore
  ) {
    let cwd = TestScratch.caseDir.path
    let unresolved = AgySubcommandResolution.unsupportedCustomCommand(
      HarnessAdapterCommand(
        executable: "/bin/sh", arguments: ["-c", "--", "agy acp \"$@\"", "_"],
        customAdapterCommand: "agy acp",
        agyLaunch: .init(executable: nil, probePrefix: nil, cwd: cwd)))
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

  func testGlobalCommandInvalidationCancelsProbeOwnedOnlyByOtherOverrideWorkspace() throws {
    let runtime = openRuntime()
    defer { runtime.finalizeForTermination() }
    let store = runtime.modelProbeStore
    let (wsA, wsB, wsX) = (UUID(), UUID(), UUID())
    let gate = AsyncGate()
    defer { gate.release() }
    provider.gates.set([gate])
    let sourceX = runtime.probeSource(
      for: .codex, workspaceId: wsX, customAdapterCommand: "cmd-a")
    let task = Task { @MainActor in
      await store.fetchModels(from: sourceX, condition: .always)
    }
    pumpMain(until: { gate.hasEntered })

    runtime.invalidateAdapterConfiguration(
      for: .codex,
      scope: .globalCommand(
        affectedWorkspaces: [wsA], retainedWorkspaces: [wsB], affectsFront: true,
        commands: .matching("cmd-a")))

    XCTAssertTrue(gate.wasCancelled)
    gate.release()
    let response = try HarnessEngineTestSupport.awaitMain { await task.value }
    XCTAssertEqual(response.result, .failed(HarnessMessages.modelProbeCancelled))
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
