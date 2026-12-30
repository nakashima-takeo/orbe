import AppKit

extension WindowController {
  var harnessConversationStore: HarnessConversationStore { harnessRuntime.conversationStore }
  var harnessConfigStore: HarnessConfigStore { harnessRuntime.configStore }
  var harnessHubRegistry: HarnessHubRegistry { harnessRuntime.hubRegistry }
  var harnessAdapterManager: HarnessAdapterManager { harnessRuntime.adapterManager }
  var harnessAdapterCoordinator: HarnessAdapterCoordinator { harnessRuntime.adapterCoordinator }
  var harnessUsageStore: HarnessUsageStore { harnessRuntime.usageStore }

  var isTerminatingHarness: Bool { session.isTerminatingHarness }

  var hasAnyLiveHarnessEntries: Bool {
    MainActor.assumeIsolated { harnessHubRegistry.hasAnyLiveEntries }
  }

  var needsDeferredHarnessShutdown: Bool {
    MainActor.assumeIsolated { harnessRuntime.needsDeferredShutdown }
  }

  @discardableResult
  func pruneUnusedHarnessAdaptersOnLaunch() -> Task<Void, Never>? {
    MainActor.assumeIsolated { harnessRuntime.pruneUnusedAdaptersOnLaunch() }
  }

  func wireHarnessAdapters() {
    MainActor.assumeIsolated {
      harnessAdapterCoordinator.onOperationsBecameIdle = { [weak self] in
        guard let self, model.settingsPalette == nil else { return }
        session.pendingAdapterRetryTab = nil
      }
    }
  }

  func hasActiveOrWaitingHarnessWork(_ tab: WorkspaceTab) -> Bool {
    guard let body = tab.harnessBody else { return false }
    return MainActor.assumeIsolated {
      harnessHubRegistry.hasActiveOrWaitingWork(conversationId: body.conversationId.uuidString)
    }
  }

  func activeOrWaitingHarnessCount(in workspace: Workspace) -> Int {
    workspace.tabs.count { hasActiveOrWaitingHarnessWork($0) }
  }

  func activeOrWaitingHarnessConversationCount() -> Int {
    MainActor.assumeIsolated { harnessHubRegistry.activeOrWaitingConversationCount }
  }

  func beginTerminationGuard() {
    MainActor.assumeIsolated {
      harnessRuntime.markTerminating()
      for ref in store.allTabs() {
        ref.tab.harnessBody?.cancelResumeTask()
      }
    }
  }

  @discardableResult
  func beginShutdownAllHarnesses() -> Task<Void, Never> {
    MainActor.assumeIsolated { harnessRuntime.beginShutdownAll() }
  }

  @MainActor
  func finalizeHarnessForTermination() {
    harnessRuntime.markTerminating()
    settleHarnessStashEditing()
    for ref in store.allTabs() {
      guard let body = ref.tab.harnessBody else { continue }
      harnessHost(of: ref.tab)?.streamModel?.flushComposerDraftForPersistence()
      body.cancelResumeTask()
    }
    harnessRuntime.finalizeForTermination()
  }

  func confirmCloseBusy(
    count: Int,
    jobs: HarnessCloseGate.WorkspaceJobs,
    scope: HarnessCloseGate.Scope,
    then proceed: @escaping () -> Void,
    onCancel: @escaping () -> Void
  ) {
    MainActor.assumeIsolated {
      HarnessCloseGate.closeAlert(
        count: count, jobs: jobs, scope: scope, language: localization.language
      )
      .beginSheetModal(for: window) { response in
        if HarnessCloseGate.shouldProceed(response) {
          proceed()
        } else {
          onCancel()
        }
      }
    }
  }
}
