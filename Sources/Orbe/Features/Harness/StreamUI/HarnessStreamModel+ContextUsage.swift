import Foundation

extension HarnessStreamModel {
  func applyContextUsageChange(sessionId: String, usage: HarnessContextUsage?) {
    guard sessionId == activeDisplayedSessionId else { return }
    setDisplayedContextUsage(usage)
  }

  func syncDisplayedContextUsage() {
    let sid = activeDisplayedSessionId
    if let preview = previewSource {
      setDisplayedContextUsage(isLive ? preview.contextUsageBySession[sid] : nil)
    } else {
      setDisplayedContextUsage(liveHub?.contextUsage(forSession: sid))
    }
  }
}
