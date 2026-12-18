import Foundation

/// 表示中セッションのコンテキスト使用量の投影（高頻度更新を確定履歴・進行中表示の再構築から切り離す）。
extension HarnessStreamModel {
  /// 表示中セッション宛ての変化だけを反映する。
  func applyContextUsageChange(sessionId: String, usage: HarnessContextUsage?) {
    guard sessionId == activeDisplayedSessionId else { return }
    setDisplayedContextUsage(usage)
  }

  /// 表示中セッションの値をハブ（プレビューでは固定値）から読み直す。非ライブ時は `nil`。
  func syncDisplayedContextUsage() {
    let sid = activeDisplayedSessionId
    if let preview = previewSource {
      setDisplayedContextUsage(isLive ? preview.contextUsageBySession[sid] : nil)
    } else {
      setDisplayedContextUsage(liveHub?.contextUsage(forSession: sid))
    }
  }
}
