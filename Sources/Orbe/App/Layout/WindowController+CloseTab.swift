import AppKit
import OrbeEditorCore

extension WindowController {
  struct GestureCloseState {
    let unsaved: [EditorDocument]
    let busyHarnessCount: Int
    let jobs: HarnessCloseGate.WorkspaceJobs
  }

  struct GestureCloseTarget {
    let scope: HarnessCloseGate.Scope
    let evaluate: () -> GestureCloseState?
    let perform: () -> Void
  }

  func closeTab(_ tab: WorkspaceTab?, origin: TabCloseOrigin) {
    guard let tab, store.canClose(tab), !isTerminatingHarness else { return }
    guard origin == .gesture else {
      performClose(tab, origin: origin)
      return
    }
    beginGestureClose(
      GestureCloseTarget(
        scope: .tab,
        evaluate: { [weak self, weak tab] in
          guard let self, let tab, self.store.workspaceIndex(of: tab) != nil else { return nil }
          let unsaved = self.isLastOfGroup(tab) ? self.faces(of: tab.group).unsavedDocuments() : []
          return GestureCloseState(
            unsaved: unsaved,
            busyHarnessCount: self.hasActiveOrWaitingHarnessWork(tab) ? 1 : 0,
            jobs: HarnessCloseGate.WorkspaceJobs())
        },
        perform: { [weak self, weak tab] in
          guard let self, let tab else { return }
          self.performClose(tab, origin: .gesture)
        }
      ))
  }

  func beginGestureClose(_ target: GestureCloseTarget) {
    guard !isConfirmingClose else { return }
    isConfirmingClose = true
    continueGestureClose(target, confirmed: GestureCloseConfirmation())
  }

  private struct GestureCloseConfirmation {
    var discardVersions: [ObjectIdentifier: Int] = [:]
    var busy = false

    @MainActor
    func unconfirmed(in unsaved: [EditorDocument]) -> [(document: EditorDocument, version: Int)] {
      unsaved.filter { discardVersions[ObjectIdentifier($0)] != $0.version }
        .map { ($0, $0.version) }
    }
  }

  private func continueGestureClose(
    _ target: GestureCloseTarget,
    confirmed: GestureCloseConfirmation
  ) {
    let abort: () -> Void = { [weak self] in
      guard let self else { return }
      self.isConfirmingClose = false
      if !self.isTerminatingHarness && self.model.overlay != .none {
        self.reconfirmFocusNextTick()
      }
    }
    guard !isTerminatingHarness, let state = target.evaluate() else {
      abort()
      return
    }
    let proceed: (GestureCloseConfirmation) -> Void = { [weak self] in
      self?.continueGestureClose(target, confirmed: $0)
    }
    var next = confirmed
    let activeIds = Set(state.unsaved.map(ObjectIdentifier.init))
    next.discardVersions = next.discardVersions.filter { activeIds.contains($0.key) }

    let unconfirmed = MainActor.assumeIsolated { next.unconfirmed(in: state.unsaved) }
    if !unconfirmed.isEmpty {
      confirmDiscard(
        unconfirmed.map(\.document),
        currentUnsaved: { target.evaluate()?.unsaved },
        then: {
          MainActor.assumeIsolated {
            for (document, version) in unconfirmed {
              next.discardVersions[ObjectIdentifier(document)] = document.isDirty ? version : nil
            }
          }
          proceed(next)
        },
        onCancel: abort
      )
    } else if !confirmed.busy, state.busyHarnessCount > 0 || !state.jobs.isEmpty {
      next.busy = true
      confirmCloseBusy(
        count: state.busyHarnessCount, jobs: state.jobs, scope: target.scope,
        then: { proceed(next) }, onCancel: abort)
    } else {
      isConfirmingClose = false
      target.perform()
    }
  }

  private func isLastOfGroup(_ tab: WorkspaceTab) -> Bool {
    guard let index = store.workspaceIndex(of: tab) else { return false }
    return !store.allTabs(in: workspaces[index]).contains { $0 !== tab && $0.group === tab.group }
  }

  func performClose(_ tab: WorkspaceTab, origin: TabCloseOrigin) {
    guard !isTerminatingHarness else { return }
    guard let index = store.workspaceIndex(of: tab) else { return }
    let ws = workspaces[index]
    let outcome = store.removeTab(tab, origin: origin)
    guard outcome != .notFound else { return }
    closeHarnessConversations(of: [tab], in: ws, origin: origin)
    switch outcome {
    case .notFound:
      return
    case .activeSelectionChanged:
      renderSelection()
    case .activeSelectionUnchanged:
      endTabRenameIfDetached()
      reconcileContent()
      refreshChrome()
    }
    finishClosing([tab], selected: nil)
    releaseFacesOfRemovedGroups()
    scheduleSave()
  }

  func finishClosing(_ tabs: [WorkspaceTab], selected: WorkspaceTab?) {
    closeTerminals(of: tabs)
    releaseTabFaces(of: tabs)
    for tab in tabs.filter({ $0 !== selected }) + tabs.filter({ $0 === selected }) {
      tab.onEvent = nil
      lastEmittedTitles[tab.id] = nil
      ControlServer.shared.emit(.tabClosed(tabId: tab.id))
    }
    scheduleSessionTitleSync()
  }

  func closeHarnessConversations(
    of tabs: [WorkspaceTab], in workspace: Workspace, origin: TabCloseOrigin
  ) {
    guard tabs.contains(where: { $0.harnessBody != nil }) else { return }
    settleHarnessStashEditing(in: tabs)
    MainActor.assumeIsolated {
      for tab in tabs {
        guard let body = tab.harnessBody else { continue }
        let conversationId = body.conversationId.uuidString
        let host = harnessHost(of: tab)
        host?.streamModel?.flushComposerDraftForPersistence()
        body.detachForClose()
        host?.detach()
        let heldByJob = harnessHubRegistry.isHeldByJob(conversationId: conversationId)
        if !heldByJob {
          harnessHubRegistry.beginShutdown(
            conversationId: conversationId,
            closure: HarnessConversationClosure(
              origin: origin.sessionLogOrigin,
              title: body.closureTitle(explicitTitle: tab.explicitTitle)),
            workspaceRootPath: workspace.rootPath.isEmpty ? nil : workspace.rootPath,
            matchingWorkspaceId: workspace.id
          )
        }
        harnessConversationStore.finalizeTabClose(
          conversationId: body.conversationId, isHeldByJob: heldByJob)
      }
      rescheduleFallbackRecoveryCheck()
    }
  }
}
