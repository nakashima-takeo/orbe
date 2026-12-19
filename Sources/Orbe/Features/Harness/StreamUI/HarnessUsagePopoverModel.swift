import Foundation

/// 詳細 Usage ポップオーバー（コンテキストと全 3 CLI の使用量）。中身は `HarnessUsagePopoverCard` が
/// `target` から末端で読む。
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

  /// ポップオーバーを閉じて `エージェント › ハーネスのフォールバック` を開く。
  func openFallbackSettings() {
    onDismiss?()
    target.policy.openSettings()
  }

  /// 全 3 CLI の使用量を間隔判定なしで取り直す。
  func refresh() {
    target.usageStore?.refresh(force: true)
  }
}
