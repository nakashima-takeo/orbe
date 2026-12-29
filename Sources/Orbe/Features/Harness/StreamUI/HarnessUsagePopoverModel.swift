import Foundation

@MainActor
@Observable
final class HarnessUsagePopoverModel {
  let workspaceId: UUID
  let tabId: Int
  let target: HarnessUsageTarget
  private(set) var focusToken = 0
  var onDismiss: (() -> Void)?

  init(workspaceId: UUID, tabId: Int, target: HarnessUsageTarget) {
    self.workspaceId = workspaceId
    self.tabId = tabId
    self.target = target
  }

  func focus() { focusToken &+= 1 }

  func openFallbackSettings() {
    onDismiss?()
    target.policy.openSettings()
  }

  func refresh() {
    target.usageStore?.refresh(force: true, isManual: true)
  }
}
