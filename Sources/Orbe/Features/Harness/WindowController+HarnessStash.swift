import AppKit

/// Stash ポップオーバーの提示・表示中の `⌃S`・書いている文の確定。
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

  /// Stash ポップオーバー表示中の `⌃S`。オーバーレイの表示中はハーネス画面がキーを裁定しないため、ここで受ける。
  func handleHarnessStashPopoverKeyDown(_ event: NSEvent) -> Bool {
    guard let popover = model.harnessStashPopover,
      HarnessStreamKeyAction.localKeyDown(for: event) == .stash
    else { return false }
    if !event.isARepeat {
      MainActor.assumeIsolated { popover.handleStashKey() }
    }
    return true
  }

  /// Stash ポップオーバーで書いている文を保存する。
  func settleHarnessStashEditing() {
    MainActor.assumeIsolated { model.harnessStashPopover?.commitEditing() }
  }
}
