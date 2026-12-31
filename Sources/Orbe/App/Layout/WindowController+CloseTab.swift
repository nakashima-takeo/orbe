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

  func closeTab(_ tab: WorkspaceTab?) {
    guard let tab, store.canClose(tab), !isTerminatingHarness else { return }
    beginGestureClose(
      GestureCloseTarget(
        scope: .tab,
        evaluate: { [weak self, weak tab] in
          guard let self, let tab, self.store.workspaceIndex(of: tab) != nil else { return nil }
          return GestureCloseState(
            unsaved: self.documentsLost(byClosing: tab),
            busyHarnessCount: self.hasActiveOrWaitingHarnessWork(tab) ? 1 : 0,
            jobs: HarnessCloseGate.WorkspaceJobs())
        },
        perform: { [weak self, weak tab] in
          guard let self, let tab else { return }
          self.session.closeTab(tab, origin: .gesture)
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

  func documentsLost(byClosing tab: WorkspaceTab) -> [EditorDocument] {
    isLastOfGroup(tab) ? faces(of: tab.group).unsavedDocuments() : []
  }

  private func isLastOfGroup(_ tab: WorkspaceTab) -> Bool {
    guard let index = store.workspaceIndex(of: tab) else { return false }
    return !store.allTabs(in: workspaces[index]).contains { $0 !== tab && $0.group === tab.group }
  }
}
