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

  @discardableResult
  func pruneUnusedHarnessAdaptersOnLaunch() -> Task<Void, Never>? {
    MainActor.assumeIsolated { harnessRuntime.pruneUnusedAdaptersOnLaunch() }
  }

  func startHarnessPluginMaintenance() {
    MainActor.assumeIsolated {
      harnessRuntime.pluginCoordinator.startMaintenance(
        updatesAutomatically: harnessRuntime.updatesPluginsAutomatically)
    }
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
