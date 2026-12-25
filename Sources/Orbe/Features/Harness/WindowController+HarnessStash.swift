import AppKit

extension WindowController {
  func showHarnessStashPopover(for tab: WorkspaceTab) {
    guard let stream = harnessPopoverStream(for: tab) else { return }
    let popover: HarnessStashPopoverModel = MainActor.assumeIsolated {
      let p = HarnessStashPopoverModel(workspaceId: current.id, tabId: tab.id, stream: stream)
      p.onDismiss = { [weak self, weak p] in
        guard let self, let p, self.model.harnessStashPopover === p else { return }
        self.dismissPalette()
      }
      return p
    }
    model.harnessStashPopover = popover
    presentHarnessPopover(.harnessStashPopover, stream: stream) { popover.focus() }
  }

  func handleHarnessStashPopoverKeyDown(_ event: NSEvent) -> Bool {
    guard let popover = model.harnessStashPopover,
      HarnessStreamKeyAction.localKeyDown(for: event) == .stash
    else { return false }
    if !event.isARepeat {
      MainActor.assumeIsolated { popover.handleStashKey() }
    }
    return true
  }

  func settleHarnessStashEditing() {
    MainActor.assumeIsolated { model.harnessStashPopover?.commitEditing() }
  }

  func settleHarnessStashEditing(in tabs: [WorkspaceTab]) {
    MainActor.assumeIsolated {
      guard let popover = model.harnessStashPopover,
        tabs.contains(where: { $0.id == popover.tabId })
      else { return }
      popover.commitEditing()
    }
  }

  func unsavedStashCount(in tabs: [WorkspaceTab]) -> Int {
    MainActor.assumeIsolated {
      tabs.compactMap(\.harnessBody).reduce(0) {
        $0
          + harnessConversationStore.unsavedStashCount(
            conversationId: $1.conversationId.uuidString)
      }
    }
  }

  func confirmDiscardStash(
    count: Int, then proceed: @escaping () -> Void, onCancel: @escaping () -> Void
  ) {
    MainActor.assumeIsolated {
      HarnessCloseGate.stashAlert(count: count, language: localization.language)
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
