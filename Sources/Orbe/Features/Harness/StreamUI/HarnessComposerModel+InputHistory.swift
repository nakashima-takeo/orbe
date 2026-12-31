import Foundation

extension HarnessComposerModel {
  func resetInputHistory() {
    historyIndex = nil
    historyEntries = []
    stashedDraft = nil
  }

  func restoreDraftFromInputHistory() {
    guard historyIndex != nil else { return }
    replaceDraftWithoutCompletion(stashedDraft ?? "")
  }

  func stepHistoryOlder(isAtFirstVisualLine: Bool) -> Bool {
    if let current = historyIndex {
      let next = min(current + 1, historyEntries.count - 1)
      if next != current, historyEntries.indices.contains(next) {
        historyIndex = next
        replaceDraftProgrammatically(historyEntries[next], discardUndo: true)
      }
      return true
    }
    guard isAtFirstVisualLine else { return false }
    let loaded = stream?.actions.loadInputHistory(currentCwd) ?? []
    guard !loaded.isEmpty else { return false }
    historyEntries = loaded
    stashedDraft = draft
    historyIndex = 0
    replaceDraftProgrammatically(historyEntries[0], discardUndo: true)
    return true
  }

  func stepHistoryNewer() -> Bool {
    guard let current = historyIndex else { return false }
    if current > 0 {
      let next = current - 1
      historyIndex = next
      replaceDraftProgrammatically(historyEntries[next], discardUndo: true)
      return true
    }
    let restored = stashedDraft ?? ""
    resetInputHistory()
    replaceDraftProgrammatically(restored, discardUndo: true)
    return true
  }
}
