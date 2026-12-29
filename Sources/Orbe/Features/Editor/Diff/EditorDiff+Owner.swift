import Foundation
import OrbeEditorCore

extension EditorDiff {
  func replaceDocument(with next: EditorDocument) {
    let previous = document
    guard source.replaceDocument(with: next) else { return }
    documentDidSwitch(from: previous)
    stale = true
  }

  func documentDirtyDidChange() {
    source.documentDirtyDidChange()
  }

  func beginWatching() { source.beginWatching() }
  func endWatching() { source.endWatching() }

  func settle() {
    guard stale, presented != nil else { return }
    refresh()
  }
}
