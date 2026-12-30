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

  func settleHarnessDrafts(of tabs: [WorkspaceTab]) {
    settleHarnessStashEditing(in: tabs)
    MainActor.assumeIsolated {
      for tab in tabs { harnessHost(of: tab)?.streamModel?.flushComposerDraftForPersistence() }
    }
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
}
