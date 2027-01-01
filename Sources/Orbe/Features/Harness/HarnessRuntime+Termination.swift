import Foundation

extension HarnessRuntime {
  var needsDeferredShutdown: Bool {
    hubRegistry.hasAnyLiveEntries || adapterManager.hasActiveTasks
      || adapterCoordinator.hasPendingWork || pluginCoordinator.hasPendingWork
      || usageStore.hasActiveProbes
      || modelProbeStore.hasActiveProbes || hookRunner.hasActiveRuns
  }

  func markTerminating() {
    cancelLaunchPrune()
    adapterConfiguration.invalidateAll()
    hubRegistry.markTerminating()
    adapterCoordinator.cancelAll()
    pluginCoordinator.cancelAll()
    usageStore.markTerminating(advancesConfigurationGeneration: false)
    modelProbeStore.markTerminating()
    hookRunner.markTerminating()
  }

  @discardableResult
  func beginShutdownAll() -> Task<Void, Never> {
    markTerminating()
    let hubTask = hubRegistry.beginShutdownAll()
    let coordinator = adapterCoordinator
    let pluginCoordinator = self.pluginCoordinator
    let usageStore = self.usageStore
    let modelProbeStore = self.modelProbeStore
    let hookRunner = self.hookRunner
    return Task { @MainActor in
      await withTaskGroup(of: Void.self) { group in
        group.addTask { await hubTask.value }
        group.addTask { @MainActor in await coordinator.cancelAllAndWait() }
        group.addTask { @MainActor in await pluginCoordinator.cancelAllAndWait() }
        group.addTask { @MainActor in await usageStore.cancelAllAndWait() }
        group.addTask { @MainActor in await modelProbeStore.cancelAllAndWait() }
        group.addTask { @MainActor in await hookRunner.cancelAllAndWait() }
      }
    }
  }

  func finalizeForTermination() {
    markTerminating()
    fallbackRecoveryScheduler.cancel()
    hubRegistry.forceImmediateShutdownForExit()
    usageStore.forceImmediateShutdownForExit()
    modelProbeStore.forceImmediateShutdownForExit()
    conversationStore.close()
    configStore.close()
  }
}
